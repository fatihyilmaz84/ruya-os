pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// First-boot setup (spec 01 §5.2), shown instead of the profile picker while no profile exists.
// Controller only: Accept (Return) continues, Back (Escape) goes to the previous step.
//
//   0 welcome -> 1 language -> 2 time zone -> 3 network (placeholder) -> 4 create the admin -> 5 done
//
// Before step 0, when the console has no keyboard or controller at all (Bluetooth.inputPresent
// is false), comes the pairing stage (T-203): the controller pairing window is open and the
// screen says to hold the pairing button. It ends when a controller pairs (the wizard goes on
// to the welcome step), or with Back (skip). It is not one of the numbered steps.
//
// Step 2 (T-213) is "Where are you?": a region list and a city list (ZoneChooser), starting on a
// zone that fits the language. Accept on a city asks Devices1.Time to set it (no admin is needed: no
// profile exists yet) and goes on; Start skips the step and leaves the zone alone.
//
// Step 4 collects a name (on-screen keyboard), a look (04 §5.19: a random avatar and colour from the start, changed in
// LookSheet) and a PIN (PIN pad, entered twice), then calls Profiles.createProfile with no admin credentials (the first
// profile needs none). The Done step is
// the only way out (finished()), so the picker never flashes between "profile created" and "all set". The shell hosts
// this and leaves it on finished().
FocusScope {
    id: setup

    property real u: 1
    // The admin step's button reaches the hint band (04 §2 "Hint shade").
    readonly property bool shadeOnBand: step === stepAdmin

    readonly property int stepCount: 6
    // The steps, by number.
    readonly property int stepZone: 2
    readonly property int stepAdmin: 4
    readonly property int stepDone: 5
    property int step: 0
    property string adminName: ""
    property string adminAvatar: ""    // drawn when the wizard opens (start), kept until it opens again
    property string adminColor: ""
    readonly property bool nameGiven: adminName.trim().length > 0
    property string message: ""
    property string messageDetail: ""  // the details line under a create failure (RUY-1347)
    property string zoneChoice: ""     // the city chosen in the time zone step ("" = none yet)
    property bool busy: false          // createProfile is in flight
    property bool created: false       // the admin exists; only Done is left
    // Once the account is being (or has been) created the shell must not drop setup, even
    // though the profile list is no longer empty.
    readonly property bool committed: busy || created

    // The controller pairing stage (T-203). `pairingSkipped`: it was left, do not come back.
    property bool pairingStage: false
    property bool pairingSkipped: false
    readonly property bool needsController: Bluetooth.inputKnown && !Bluetooth.inputPresent
    onNeedsControllerChanged: maybeEnterPairing()

    function maybeEnterPairing() {
        if (!enabled || pairingStage || pairingSkipped || step !== 0 || committed || !needsController)
            return
        pairingStage = true
        focusStep()
    }

    function leavePairing(skip) {
        if (!pairingStage)
            return
        if (skip)
            Sfx.back()
        else
            Sfx.select()
        pairingStage = false
        pairingSkipped = true
        focusStep()
    }

    // What A and B do on this step, for the shell's hint bar. Not on the first step (nothing
    // before it) nor once the account exists (B does nothing); the keyboard and the PIN pad take B.
    readonly property var hints: {
        if (pairingStage)
            return pairHint.timedOut ? [{ action: "accept", text: qsTr("Try again") }, { action: "back", text: qsTr("Skip") }]
                                     : [{ action: "back", text: qsTr("Skip") }]
        if (pad.shown)
            return pad.modalHints
        if (lookSlot.shown)
            return lookSlot.sheet.modalHints
        const a = { action: "accept", text: step === stepAdmin || step === stepZone ? qsTr("Select") : qsTr("Next") }
        if (step === 0 || step === stepDone || busy)
            return step === 0 || step === stepDone ? [a] : []
        if (step === stepZone)
            return [a, { action: "back", text: qsTr("Back") }, { action: "options", text: qsTr("Skip") }]
        return [a, { action: "back", text: qsTr("Back") }]
    }

    signal finished()

    function start() {
        step = 0
        // Started again (the profile service came back): nothing of the last run stays open over the welcome step.
        lookSlot.close()
        for (const modal of [nameEntry, zoneEntry, pad]) {
            if (modal.shown)
                modal.close()
        }
        adminName = ""
        const fresh = Profiles.freshLook()
        adminAvatar = fresh.avatar
        adminColor = fresh.color
        zoneChoice = ""
        zoneFailed = false
        zoneAsked = false
        tell("", "")
        busy = false
        created = false
        // Starting again while the pairing stage shows leaves it, and its window, alone.
        if (!(pairingStage && needsController))
            pairingStage = false
        pairingSkipped = false
        focusStep()
        maybeEnterPairing()
    }

    function focusStep() {
        if (step === 1) {
            languageRow.forceActiveFocus()
        } else if (step === stepZone) {
            enterZone()
        } else if (step === stepAdmin) {
            adminPane.reflow()
            adminPane.showTop()     // not the scroll it was left with: with a name given, no row of it places the view
            if (nameGiven) {
                createRow.forceActiveFocus()
            } else {
                nameRow.forceActiveFocus()
                adminPane.ensureFocusedVisible()
            }
        } else
            keySink.forceActiveFocus()
    }

    // The time zone step: begin on the choice made before, else on the zone the console already has
    // (if it is not the factory UTC), else on one that fits the language.
    function enterZone() {
        const set = TimeZone.timezone
        const fallback = set !== "UTC" ? set : TimeZone.defaultZoneFor(DeviceSettings.language)
        zoneChooser.current = set
        zoneChooser.start(zoneChoice.length > 0 ? zoneChoice : fallback)
        zoneChooser.forceActiveFocus()
    }

    // ListTimezones can answer after the wizard reached the step: begin again, so the default for
    // the language is not lost to the zone the console has now (UTC).
    Connections {
        target: TimeZone
        function onTimezonesChanged() {
            if (setup.step === setup.stepZone && setup.zoneChoice.length === 0 && TimeZone.timezones.length > 0)
                setup.enterZone()
        }
    }

    // The service refused or failed to set the chosen zone: the Done step says so (T-295). The answer
    // comes long before Done (network and admin come between), so it is kept here.
    property bool zoneFailed: false
    property bool zoneAsked: false

    Connections {
        target: TimeZone
        function onSetTimezoneFinished(name, status) {
            if (!setup.zoneAsked || name !== setup.zoneChoice)
                return                  // no ask of ours, or a late answer for an earlier pick
            setup.zoneAsked = false
            setup.zoneFailed = status !== "ok"
        }
    }

    function chooseZone(zone) {
        zoneChoice = zone
        zoneFailed = false
        zoneAsked = true
        TimeZone.setTimezone(zone)      // nothing waits for the answer: Settings can change it later
        next()
    }

    function skipZone() {
        Sfx.select()
        next()
    }

    function next() {
        if (step >= stepCount - 1) {
            Sfx.select()
            finished()
            return
        }
        Sfx.select()
        step += 1
        focusStep()
    }

    function back() {
        Sfx.back()
        if (step === 0 || step === stepDone || busy)
            return                      // nothing before the start; the account exists once Done shows
        step -= 1
        focusStep()
    }

    // The line under the create row and the details line under it, always set together.
    function tell(text, detail) {
        message = text
        messageDetail = detail
    }

    function startCreate() {
        if (busy)
            return
        if (!nameGiven) {
            Sfx.back()
            tell(qsTr("Enter a name first."), "")
            return
        }
        tell("", "")
        pad.collect(qsTr("Choose a PIN"), true)
    }

    Keys.onPressed: event => {
        if (pairingStage) {
            // Nothing but Try again and Skip here; the pad that pairs ends the stage by itself.
            if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter) && !event.isAutoRepeat) {
                if (pairHint.timedOut) {
                    Sfx.select()
                    pairHint.retry()
                }
            } else if (BackKey.isBackOrBackspace(event.key) && !event.isAutoRepeat) {
                leavePairing(true)
            }
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            if (step !== stepAdmin && step !== stepZone)
                next()
        } else if (event.key === Qt.Key_Menu && step === stepZone) {
            if (!event.isAutoRepeat)
                skipZone()
        } else if (BackKey.isBackOrBackspace(event.key)) {
            back()
        }
        event.accepted = true           // modal: nothing leaks to the picker or the home shelf
    }

    // Receives keys on the steps that have no control of their own.
    Item {
        id: keySink
        focus: true
        Accessible.role: Accessible.Pane
        // Per step, so a screen reader says where the wizard is (steps 1, 2 and 4 focus their own controls).
        Accessible.name: setup.pairingStage ? qsTr("Connect a controller")
                       : setup.step === setup.stepDone ? qsTr("You're all set")
                       : setup.step === 3 ? qsTr("Network")
                       : qsTr("Welcome to RuyaOS")
    }

    Connections {
        target: Profiles
        function onCreateFinished(status) {
            if (!setup.busy)
                return
            setup.busy = false
            if (status === "ok") {
                setup.created = true
                setup.tell("", "")
                setup.step = setup.stepDone
                setup.focusStep()
            } else {
                Sfx.back()
                setup.tell(ProfileStatus.describeCreate(status, 0, 0), ProfileStatus.detail(status))
                createRow.forceActiveFocus()
            }
        }
    }

    component Pill: Rectangle {
        id: pill
        property string label
        implicitWidth: pillText.implicitWidth + 96 * setup.u
        implicitHeight: Theme.rowHeight * setup.u
        radius: height / 2
        color: Theme.focusFill
        border.width: Theme.focusRingWidth * setup.u
        border.color: Theme.focusRing
        Text {
            id: pillText
            anchors.centerIn: parent
            text: pill.label
            color: Theme.text
            font.pixelSize: Theme.typeHeadline * setup.u
            font.weight: Theme.weightDemiBold
        }
    }

    component Progress: Column {
        id: progress
        property bool labelShown: true
        property string labelName       // the label's objectName
        spacing: Theme.spaceS * setup.u

        Row {
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: Theme.spaceS * setup.u
            Repeater {
                model: setup.stepCount
                Rectangle {
                    required property int index
                    width: 16 * setup.u
                    height: width
                    radius: width / 2
                    color: index <= setup.step ? Theme.text : "transparent"
                    border.color: Theme.textDim
                    border.width: 2 * setup.u
                }
            }
        }
        Text {
            objectName: progress.labelName
            visible: progress.labelShown
            anchors.horizontalCenter: parent.horizontalCenter
            text: qsTr("Step %1 of %2").arg(setup.step + 1).arg(setup.stepCount)
            color: Theme.text
            font.pixelSize: Theme.typeCaption * setup.u
        }
    }

    // ---- progress ----
    Progress {
        visible: !setup.pairingStage && setup.step !== setup.stepAdmin
        anchors { top: parent.top; topMargin: 2 * Theme.spaceXxxl * setup.u; horizontalCenter: parent.horizontalCenter }
        labelName: "setupStepLabel"
    }

    // ---- pairing stage: no keyboard or controller yet ----
    Column {
        objectName: "setupPairing"
        visible: setup.pairingStage
        anchors.centerIn: parent
        width: 1000 * setup.u
        spacing: Theme.spaceM * setup.u
        Text {
            objectName: "setupPairingTitle"
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: qsTr("Connect a controller")
            color: Theme.text
            font.pixelSize: Theme.typeDisplay * setup.u
            font.weight: Theme.weightLight
        }
        ControllerPairHint {
            id: pairHint
            objectName: "setupPairHint"
            width: parent.width
            u: setup.u
            active: setup.pairingStage && setup.enabled
            showFamilies: true
            onPaired: setup.leavePairing(false)
        }
        Pill {
            objectName: "setupPairRetry"
            anchors.horizontalCenter: parent.horizontalCenter
            visible: pairHint.timedOut
            label: qsTr("Press A to try again")
        }
    }

    // ---- step 0: welcome ----
    Column {
        objectName: "setupWelcome"
        visible: setup.step === 0 && !setup.pairingStage
        anchors.centerIn: parent
        width: 1000 * setup.u
        spacing: Theme.spaceM * setup.u
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: qsTr("Welcome to RuyaOS")
            color: Theme.text
            font.pixelSize: Theme.typeDisplay * setup.u
            font.weight: Theme.weightLight
        }
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: qsTr("Let's get your console ready. It only takes a minute, and you only need your controller.")
            color: Theme.text
            font.pixelSize: Theme.typeBody * setup.u
        }
        Pill { anchors.horizontalCenter: parent.horizontalCenter; label: qsTr("Press A to start") }
    }

    // ---- step 1: language ----
    Column {
        objectName: "setupLanguage"
        visible: setup.step === 1
        anchors.centerIn: parent
        width: 1000 * setup.u
        spacing: Theme.spaceM * setup.u
        Text {
            objectName: "setupLanguageTitle"
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: qsTr("Language")
            color: Theme.text
            font.pixelSize: Theme.typeDisplay * setup.u
            font.weight: Theme.weightLight
        }
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: qsTr("Use left and right to choose. You can change this later in Settings.")
            color: Theme.text
            font.pixelSize: Theme.typeBody * setup.u
        }
        ChoiceRow {
            id: languageRow
            objectName: "setupLanguageRow"
            u: setup.u
            label: qsTr("Language")
            acceptSteps: false          // A continues the wizard
            options: [
                { value: "en", label: "English" },
                { value: "tr", label: "Türkçe" },
            ]
            onEdited: v => DeviceSettings.language = v
        }
        Binding { target: languageRow; property: "value"; value: DeviceSettings.language }
        Pill { anchors.horizontalCenter: parent.horizontalCenter; label: qsTr("Press A to continue") }
    }

    // ---- step 2: time zone ----
    Column {
        objectName: "setupZone"
        visible: setup.step === setup.stepZone
        anchors { top: parent.top; topMargin: 3 * Theme.spaceXxxl * setup.u; horizontalCenter: parent.horizontalCenter }
        width: 1100 * setup.u
        spacing: Theme.spaceM * setup.u
        Text {
            objectName: "setupZoneTitle"
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: qsTr("Where are you?")
            color: Theme.text
            font.pixelSize: Theme.typeDisplay * setup.u
            font.weight: Theme.weightLight
        }
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: qsTr("Choose your region, then your city, so the clock is right. You can change this later in Settings.")
            color: Theme.text
            font.pixelSize: Theme.typeBody * setup.u
        }
        ZoneChooser {
            id: zoneChooser
            objectName: "setupZoneChooser"
            prefix: "setupZone"
            anchors.horizontalCenter: parent.horizontalCenter
            u: setup.u
            visibleRows: 3          // the Search row takes the fourth: content stays above the hint bar (04 Layout)
            onChosen: zone => setup.chooseZone(zone)
            onCancelled: setup.back()
            onSearchRequested: text => zoneEntry.open(qsTr("Search for a city"), text, {})
        }
    }

    // ---- step 3: network (placeholder) ----
    Column {
        objectName: "setupNetwork"
        visible: setup.step === 3
        anchors.centerIn: parent
        width: 1000 * setup.u
        spacing: Theme.spaceM * setup.u
        Text {
            objectName: "setupNetworkTitle"
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: qsTr("Network")
            color: Theme.text
            font.pixelSize: Theme.typeDisplay * setup.u
            font.weight: Theme.weightLight
        }
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: qsTr("Network setup comes later. A wired connection works without any setup.")
            color: Theme.text
            font.pixelSize: Theme.typeBody * setup.u
        }
        Pill { anchors.horizontalCenter: parent.horizontalCenter; label: qsTr("Press A to continue") }
    }

    // ---- step 4: create the admin ----
    // 04 §5.19: centred between the top safe edge and the hint bar. Where the screen is low the disc is small and then, with
    // the step line and the sentence, gone (the row shows it). What does not fit scrolls above the button, which stays.
    Column {
        id: adminStep
        objectName: "setupAdmin"
        visible: setup.step === setup.stepAdmin
        readonly property real designHeight: setup.u > 0 ? setup.height / setup.u : 0
        readonly property bool tight: designHeight < 900                      // token-ok: component-local, 04 §5.19
        readonly property bool bare: designHeight < 700                       // token-ok: component-local, 04 §5.19
        readonly property real bandTop: Theme.bandTop(setup.height)
        readonly property real bandHeight: Math.max(0, Theme.bandBottom(setup.height, setup.u) - bandTop)
        readonly property real messageLine: Math.round(Theme.typeBody * Theme.lineFactor * setup.u)
        // The step fits with a line kept for a refusal: it is kept, so a refusal moves nothing, and the details line hangs
        // under it. Where the pane scrolls anyway, the sentences take their room when they come.
        readonly property bool lineKept: adminPane.naturalHeight + spacing + createRow.height + buttonBlock.spacing
                                         + messageLine <= bandHeight
        width: Math.min(1000 * setup.u, setup.width * (1 - 2 * Theme.safeArea))  // token-ok: component-local, 04 §5.19
        anchors.horizontalCenter: parent.horizontalCenter
        y: bandTop + Math.max(0, (bandHeight - height) / 2)
        spacing: (tight ? Theme.spaceS : Theme.spaceM) * setup.u

        SettingsPane {
            id: adminPane
            objectName: "setupAdminPane"
            width: parent.width
            height: Math.max(0, Math.min(naturalHeight, adminStep.bandHeight - buttonBlock.height - adminStep.spacing))
            u: setup.u
            rowSpacing: adminStep.spacing
            nextPeeks: false            // this step scrolls by whole items, also where it is low (04 §5.19)
            below: createRow
            leftExits: false
            exitSound: false            // back() has the cue
            onExitRequested: setup.back()

            Progress {
                objectName: "setupAdminProgress"
                width: parent.width
                labelShown: !adminStep.bare
                labelName: "setupAdminStepLabel"
            }
            Text {
                objectName: "setupAdminTitle"
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                text: qsTr("Create your profile")
                color: Theme.text
                font.pixelSize: Theme.typeDisplay * setup.u
                font.weight: Theme.weightLight
            }
            Text {
                objectName: "setupAdminSentence"
                visible: !adminStep.bare
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                text: qsTr("You will be the admin of this console.")
                color: Theme.text
                font.pixelSize: Theme.typeBody * setup.u
            }
            PersonDisc {
                objectName: "setupDisc"
                visible: !adminStep.bare
                anchors.horizontalCenter: parent.horizontalCenter
                width: adminStep.bare ? 0 : (adminStep.tight ? 96 : 160) * setup.u   // token-ok: component-local, 04 §5.19
                name: setup.adminName
                fill: ProfileLooks.color(setup.adminColor).value
                picture: ProfileLooks.avatar(setup.adminAvatar).picture
            }
            SettingRow {
                id: nameRow
                objectName: "setupNameRow"
                kind: "page"
                u: setup.u
                label: qsTr("Name")
                value: setup.adminName.length > 0 ? setup.adminName : qsTr("Not set")
                onActivated: {
                    if (!setup.busy)
                        nameEntry.open(qsTr("Your name"), setup.adminName, { maxLength: 32, layout: "text" })
                }
            }
            LookRow {
                id: lookRow
                objectName: "setupLookRow"
                u: setup.u
                discShown: adminStep.bare
                lookName: setup.adminName
                avatar: setup.adminAvatar
                colorId: setup.adminColor
                onActivated: {
                    if (!setup.busy)
                        lookSlot.open()
                }
            }
        }
        Column {
            id: buttonBlock
            width: parent.width
            spacing: Theme.spaceXs * setup.u        // clear of the button's focus ring

            SettingRow {
                id: createRow
                objectName: "setupCreateRow"
                kind: "action"
                emphasis: "primary"
                u: setup.u
                label: qsTr("Choose a PIN and finish")
                value: setup.busy ? qsTr("Creating…") : ""
                dimmed: !setup.nameGiven
                property bool answers: setup.message === ""     // the hint bar keeps its A until the reason stands there
                Keys.onUpPressed: {
                    lookRow.forceActiveFocus()
                    adminPane.ensureFocusedVisible()
                    Sfx.navigate()
                }
                onActivated: setup.startCreate()
            }
            Item {
                objectName: "setupReason"
                visible: adminStep.lineKept || setup.message !== ""
                width: parent.width
                height: adminStep.lineKept ? Math.max(adminStep.messageLine, messageText.implicitHeight) : reason.height

                Column {
                    id: reason
                    width: parent.width

                    Text {
                        id: messageText
                        objectName: "setupMessage"
                        visible: text !== ""
                        width: parent.width
                        height: Math.max(adminStep.messageLine, implicitHeight)
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        textFormat: Text.PlainText
                        text: setup.message
                        color: Theme.errorText
                        font.pixelSize: Theme.typeBody * setup.u
                        wrapMode: Text.Wrap
                    }
                    Text {
                        objectName: "setupMessageDetail"
                        visible: text !== ""
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        textFormat: Text.PlainText
                        text: setup.messageDetail
                        color: Theme.text
                        font.pixelSize: Theme.typeCaption * setup.u
                        elide: Text.ElideRight
                    }
                }
            }
        }
    }

    // ---- step 5: done ----
    Column {
        objectName: "setupDone"
        visible: setup.step === setup.stepDone
        anchors.centerIn: parent
        width: 1000 * setup.u
        spacing: Theme.spaceM * setup.u
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: qsTr("You're all set")
            color: Theme.text
            font.pixelSize: Theme.typeDisplay * setup.u
            font.weight: Theme.weightLight
        }
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            text: qsTr("Welcome, %1.").arg(setup.adminName.trim())
            color: Theme.text
            font.pixelSize: Theme.typeBody * setup.u
        }
        Pill { anchors.horizontalCenter: parent.horizontalCenter; label: qsTr("Press A to continue") }
        Text {
            objectName: "setupZoneFailed"
            visible: setup.zoneFailed
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            text: qsTr("Could not set the time zone. You can change it later in Settings > System.")
            color: Theme.errorText
            font.pixelSize: Theme.typeCaption * setup.u
        }
    }

    // Full-screen layer for the keyboard and the PIN pad.
    Item {
        id: modalLayer
        anchors.fill: parent
        z: 5

        TextEntry {
            id: nameEntry
            objectName: "setupNameEntry"
            width: parent.width
            height: parent.height
            u: setup.u
            onAccepted: text => {
                setup.adminName = text
                setup.tell("", "")
                createRow.forceActiveFocus()
            }
        }

        LookSlot {
            id: lookSlot
            anchors.fill: parent
            u: setup.u
            sheetName: "setupLook"
            personName: setup.adminName
            avatar: setup.adminAvatar
            colorId: setup.adminColor
            onAvatarChosen: id => setup.adminAvatar = id
            onColorChosen: id => setup.adminColor = id
            onClosed: {
                if (setup.step !== setup.stepAdmin)
                    return
                lookRow.forceActiveFocus()
                adminPane.ensureFocusedVisible()
            }
        }

        TextEntry {
            id: zoneEntry
            objectName: "setupZoneEntry"
            width: parent.width
            height: parent.height
            u: setup.u
            onAccepted: text => zoneChooser.applyFilter(text)
        }

        PinPad {
            id: pad
            objectName: "setupPinPad"
            width: parent.width
            height: parent.height
            u: setup.u
            onClosed: createRow.forceActiveFocus()
            onCollected: pin => {
                setup.busy = true
                Profiles.createProfile("", "", { name: setup.adminName.trim(), role: "admin",
                                                 avatar: setup.adminAvatar, color: setup.adminColor }, pin)
            }
        }
    }
}
