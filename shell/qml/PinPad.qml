pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Modal PIN entry, fully controller-driven: D-pad moves over the keypad, Accept presses the
// focused key, Back deletes a digit (or closes when empty), Menu/Start submits.
// Keyboards can also type digits, Backspace, and Enter (keypad) to submit.
//
// Modes:
//   "verify"           open(profile): checks the PIN with Profiles.switchTo (sign-in).
//   "collect"          collect(prompt, false): hands the PIN to the caller (collected(pin)),
//                      calls no service. A prompt that names somebody has "%1" for it and passes the name
//                      apart, collect(prompt, confirm, name), so only the name is cut in a long title.
//   "collect-confirm"  collect(prompt, true): asks twice; on a mismatch shows "PINs don't
//                      match" and starts over.
//   "admin"            verifyAdmin(prompt, adminId): checks an admin's PIN with Profiles.verifyAdmin
//                      (the same service lockout as a sign-in) and answers verified(); a wrong PIN
//                      shows the attempts message, a lockout dims the pad and counts down, as in
//                      "verify" (RUY-499).
//                      approve() is the one way to have an admin's word for what the active profile asks: an admin's
//                      own profile gives it at once (verified(), no pad), anyone else enters an admin's PIN, and with no
//                      admin on the console it says so and answers cancelled().
//   "player"           verifyPlayer(profile, deviceId): checks a joining player's PIN with
//                      Profiles.verifyPin (never a sign-in; the lockout is the profile's, shared with
//                      sign-in) and answers verified(pin), for "Who's playing?" (RUY-628). Wrong PIN and
//                      lockout as in "admin". With a deviceId the pad line (the pad's icon and name) sits
//                      above the title; the other modes have none.
// In the collect, admin and player modes Back on an empty pad also emits cancelled() (after closed()).
// At a large UI size the whole pad is drawn in a smaller unit, `du`, so it lies between the top safe edge and the
// hint bar (04 §5.15, RUY-2126). The item must fill the screen.
FocusScope {
    id: pad

    property real u: 1
    property var profile: ({})
    property string entered: ""
    property string message: ""
    property bool busy: false
    property int lockSecs: 0
    property bool shown: false
    property string mode: "verify"     // "verify" | "collect" | "collect-confirm" | "admin" | "player"
    property string adminId: ""        // admin mode: whose PIN is asked
    property string deviceId: ""       // player mode: the pad that asks ("" for no pad line)
    // The pad's own scrim; off where the host already draws one (the "Who's playing?" prompt).
    property bool scrimShown: true
    property string prompt: ""         // title in the collect modes
    property string promptName: ""     // ... the name that "%1" in it stands for ("" for none)
    property int stage: 0              // collect-confirm: 0 = first entry, 1 = confirmation
    property string firstEntry: ""

    readonly property int minDigits: 4
    readonly property int maxDigits: 6
    // Locked out by the service (verify mode): the keys look disabled and take no input.
    readonly property bool locked: lockSecs > 0

    // What the hint bar says (Shell.hintList, WhosPlaying): Back deletes a digit, or leaves on an empty pad.
    readonly property var modalHints: [{ action: "accept", text: qsTr("Select") },
                                       { action: "back", text: entered.length > 0 ? qsTr("Delete") : qsTr("Back") }]

    // Whose pad it is, a focus scope: gets the focus back when the pad closes with it. null: the user sees to it in `closed`.
    property Item owner: null

    signal closed()
    signal collected(string pin)        // collect modes: the PIN the user entered (and confirmed)
    signal cancelled()                  // collect and admin modes: closed without a PIN
    // admin and player modes: the PIN was right (the pad has closed). `pin` is the player's PIN in
    // player mode, for a caller that must sign the profile in (a Switch); "" in admin mode.
    signal verified(string pin)

    // Player mode: the pad line's pad.
    readonly property var padRecord: deviceId !== "" ? Input.devices.find(d => d.id === deviceId) : undefined
    readonly property bool padLineShown: mode === "player" && deviceId !== ""
    // The modes whose title names a profile ("Enter PIN for %1").
    readonly property bool namesProfile: mode === "verify" || mode === "player"
    // The title is a sentence and, in "%1" of it, a name; `titleName` "" is a sentence alone.
    readonly property string titleSentence: namesProfile ? qsTr("Enter PIN for %1") : stage === 1 ? qsTr("Confirm PIN") : prompt
    readonly property string titleName: namesProfile ? (profile.name ?? "") : stage === 1 ? "" : promptName

    // The pad's parts, in design px (times du).
    readonly property real dotSize: 22          // token-ok: component-local, 04 PIN pad
    readonly property real messageHeight: 36    // token-ok: component-local, 04 PIN pad
    readonly property real keySize: 120         // token-ok: component-local, 04 PIN pad
    readonly property real keySpacing: 20       // token-ok: component-local, 04 PIN pad

    // The pad's height at `u`, from the same numbers it is drawn with; `du` is `u` times what makes it fit.
    readonly property real padLineNatural: Math.max(Theme.iconM * u, nameProbe.implicitHeight)
    readonly property real naturalHeight: (padLineShown ? padLineNatural + Theme.spaceM * u : 0)
        + titleProbe.implicitHeight + (dotSize + messageHeight + 4 * (keySize + keySpacing) + 3 * Theme.spaceM) * u
    readonly property real fit: Theme.bandFit(height, u, naturalHeight)
    readonly property real du: u * fit

    // The screen saver starts (T-202): a PIN pad never stays up, half typed, behind it.
    Connections {
        target: IdleClock
        function onSaverStarted() {
            if (pad.shown) {
                pad.entered = ""
                pad.firstEntry = ""
                pad.cancel()
            }
        }
    }

    function collect(promptText, confirm, name) {
        mode = confirm ? "collect-confirm" : "collect"
        prompt = promptText
        promptName = name ?? ""
        profile = {}
        stage = 0
        firstEntry = ""
        entered = ""
        message = ""
        lockSecs = 0
        busy = false
        shown = true
        keys.currentIndex = 0
        keys.forceActiveFocus()
    }

    function approve() {
        if ((Profiles.active.role ?? "") === "admin") {
            verified("")
            return
        }
        const admin = Profiles.profiles.find(p => p.role === "admin")
        if (!admin) {
            Sfx.error()
            Notifications.show(ProfileStatus.describe("not-allowed", 0, 0), "error")
            cancelled()
            return
        }
        verifyAdmin(qsTr("Enter an admin's PIN"), admin.id)
    }

    function verifyAdmin(promptText, id) {
        mode = "admin"
        prompt = promptText
        promptName = ""
        adminId = id
        profile = {}
        stage = 0
        firstEntry = ""
        entered = ""
        message = ""
        lockSecs = 0
        busy = false
        shown = true
        keys.currentIndex = 0
        keys.forceActiveFocus()
    }

    function verifyPlayer(p, device) {
        mode = "player"
        if (p.id !== profile.id)
            lockSecs = 0                // the countdown belongs to the profile that was locked
        profile = p
        deviceId = device ?? ""
        stage = 0
        firstEntry = ""
        entered = ""
        message = ""
        busy = false
        shown = true
        keys.currentIndex = 0
        keys.forceActiveFocus()
    }

    function open(p) {
        mode = "verify"
        if (p.id !== profile.id)
            lockSecs = 0                // the countdown belongs to the profile that was locked
        profile = p
        stage = 0
        firstEntry = ""
        entered = ""
        message = ""
        busy = false
        shown = true
        keys.currentIndex = 0
        keys.forceActiveFocus()
    }

    function close() {
        const had = activeFocus
        shown = false
        entered = ""                   // a half-typed PIN never outlives the pad (sign-out, the screen saver)
        firstEntry = ""
        if (had && owner)
            owner.forceActiveFocus()
        closed()
    }

    function press(key) {
        if (busy || locked)
            return
        if (key === "del") {
            entered = entered.slice(0, -1)
        } else if (key === "ok") {
            submit()
        } else if (entered.length < maxDigits) {
            entered += key
            message = ""
        }
    }

    function cancel() {
        const wasCollecting = mode !== "verify"
        close()
        if (wasCollecting)
            cancelled()
    }

    function finishCollect() {
        const pin = entered
        entered = ""
        close()                        // first: the caller may open the pad again from collected()
        collected(pin)
    }

    // Error feedback for the dots; skipped under reduced motion (the message and sound remain).
    function shakeDots() {
        if (!Theme.reducedMotion)
            shake.restart()
    }

    function submit() {
        if (busy || locked || entered.length < minDigits)
            return
        if (mode === "verify") {
            busy = true
            Profiles.switchTo(profile.id, entered)
        } else if (mode === "admin") {
            busy = true
            Profiles.verifyAdmin(adminId, entered)
        } else if (mode === "player") {
            busy = true
            Profiles.verifyPin(profile.id, entered)
        } else if (mode === "collect") {
            Sfx.select()
            finishCollect()
        } else if (stage === 0) {
            Sfx.select()
            firstEntry = entered
            entered = ""
            message = ""
            stage = 1
        } else if (entered === firstEntry) {
            Sfx.select()
            finishCollect()
        } else {
            message = qsTr("PINs don't match")
            Sfx.error()
            shakeDots()
            entered = ""
            firstEntry = ""
            stage = 0
        }
    }

    visible: opacity > 0
    opacity: shown ? 1 : 0
    enabled: shown
    Behavior on opacity { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }

    Connections {
        target: Profiles
        function onSwitchFinished(id, status, attemptsLeft, retryAfterSecs) {
            if (!pad.shown || pad.mode !== "verify" || id !== pad.profile.id)
                return
            pad.busy = false
            pad.entered = ""
            if (status === "ok") {
                Sfx.select()
                pad.close()
            } else if (status === "locked-out") {
                pad.lockSecs = retryAfterSecs
                pad.message = ""
                Sfx.error()
                pad.shakeDots()
            } else if (status === "wrong-pin") {
                pad.message = qsTr("Wrong PIN. %n attempt(s) left.", "", attemptsLeft)
                Sfx.error()
                pad.shakeDots()
            } else {
                pad.message = qsTr("Could not sign in (%1).").arg(status)
            }
        }
    }

    Connections {
        target: Profiles
        function onVerifyAdminFinished(id, status, attemptsLeft, retryAfterSecs) {
            if (!pad.shown || pad.mode !== "admin" || id !== pad.adminId)
                return
            pad.busy = false
            pad.entered = ""
            if (status === "ok") {
                Sfx.select()
                pad.close()
                pad.verified("")
            } else if (status === "locked-out") {
                pad.lockSecs = retryAfterSecs
                pad.message = ""
                Sfx.error()
                pad.shakeDots()
            } else {
                pad.message = ProfileStatus.describe(status, attemptsLeft, retryAfterSecs)
                Sfx.error()
                pad.shakeDots()
            }
        }
    }

    Connections {
        target: Profiles
        function onPinVerified(id, status, attemptsLeft, retryAfterSecs) {
            if (!pad.shown || pad.mode !== "player" || id !== pad.profile.id)
                return
            pad.busy = false
            const pin = pad.entered
            if (status === "ok") {
                Sfx.select()
                pad.close()             // it clears the PIN: only the caller's verified(pin) has it now
                pad.verified(pin)
                return
            }
            pad.entered = ""
            if (status === "locked-out") {
                pad.lockSecs = retryAfterSecs
                pad.message = ""
                Sfx.error()
                pad.shakeDots()
            } else {
                pad.message = ProfileStatus.describe(status, attemptsLeft, retryAfterSecs)
                Sfx.error()
                pad.shakeDots()
            }
        }
    }

    Timer {
        running: pad.locked
        interval: 1000
        repeat: true
        onTriggered: pad.lockSecs -= 1
    }

    Rectangle {
        objectName: "pinScrim"
        anchors.fill: parent
        visible: pad.scrimShown
        color: Theme.scrim
    }

    // The pad's text lines at `u`: the drawn ones are these times `fit` (a font's pixel size is whole, so their
    // own height is not).
    Text {
        id: titleProbe
        visible: false
        text: "Ig"
        font.pixelSize: Theme.typeTitle * pad.u
        font.weight: Theme.weightDemiBold
        Accessible.ignored: true
    }
    Text {
        id: nameProbe
        visible: false
        text: "Ig"
        font.pixelSize: Theme.typeBody * pad.u
        Accessible.ignored: true
    }

    Column {
        id: content
        anchors.centerIn: parent
        anchors.verticalCenterOffset: Theme.bandShift(pad.height, pad.u, height)
        spacing: Theme.spaceM * pad.du

        // The title is one line, at most three card widths (T-312). Only the name in it is cut (an ellipsis
        // inside it), so the instruction stays whatever the language puts after the name ("%1 için PIN
        // girin"): `frameMetrics` measures the sentence around an empty name and `nameMetrics` fits the name
        // into what is left. A Turkish sentence puts no suffix on "%1". The accessible name is the whole title.
        readonly property real titleCap: 3 * Theme.cardProfileWidth * pad.du
        function titled(name) { return pad.titleSentence.replace("%1", () => name) }   // an empty name too: never a bare "%1"

        TextMetrics {
            id: frameMetrics
            font: pinTitle.font
            text: content.titled("")
        }
        TextMetrics {
            id: nameMetrics
            font: pinTitle.font
            elide: Text.ElideRight
            elideWidth: Math.max(0, content.titleCap - frameMetrics.advanceWidth)
            text: pad.titleName
        }

        // Player mode: the asking pad's icon and name above the title (04 "PIN pad", RUY-628).
        Row {
            objectName: "pinPadLine"
            anchors.horizontalCenter: parent.horizontalCenter
            visible: pad.padLineShown
            height: pad.padLineNatural * pad.fit
            spacing: Theme.spaceS * pad.du
            Icon {
                anchors.verticalCenter: parent.verticalCenter
                u: pad.du
                size: Theme.iconM
                name: pad.padRecord ? DeviceIcons.iconFor("controller", pad.padRecord.family ?? "", pad.padRecord.model ?? "")
                                    : "sports_esports"
            }
            Text {
                objectName: "pinPadName"
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: pad.padRecord ? DeviceIcons.padNameFit(pad.padRecord.id, pad.padRecord.name ?? "",
                                                                             pad.padRecord.family ?? "", 30) : ""
                color: Theme.text
                font.pixelSize: Theme.typeBody * pad.du
            }
        }

        Text {
            id: pinTitle
            objectName: "pinTitle"
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.min(implicitWidth, content.titleCap)
            height: titleProbe.implicitHeight * pad.fit
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight          // a prompt from a caller, which has no name to cut
            textFormat: Text.PlainText
            Accessible.role: Accessible.StaticText
            Accessible.name: content.titled(pad.titleName)
            text: content.titled(nameMetrics.elidedText)
            color: Theme.text
            font.pixelSize: Theme.typeTitle * pad.du
            font.weight: Theme.weightDemiBold
        }

        Row {
            id: dots
            objectName: "pinDots"
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: Theme.spaceS * pad.du
            opacity: pad.locked ? Theme.disabledOpacity : 1
            Repeater {
                model: Math.max(pad.minDigits, pad.entered.length)
                Rectangle {
                    required property int index
                    width: pad.dotSize * pad.du
                    height: width
                    radius: width / 2
                    color: index < pad.entered.length ? Theme.text : "transparent"
                    border.color: Theme.textDim
                    border.width: 2 * pad.du
                }
            }
            SequentialAnimation {
                id: shake
                objectName: "pinShake"
                loops: 2
                NumberAnimation { target: dots; property: "anchors.horizontalCenterOffset"; to: Theme.shakeDistance * pad.du; duration: Theme.shakeQuickMs }
                NumberAnimation { target: dots; property: "anchors.horizontalCenterOffset"; to: -Theme.shakeDistance * pad.du; duration: Theme.shakeSlowMs }
                NumberAnimation { target: dots; property: "anchors.horizontalCenterOffset"; to: 0; duration: Theme.shakeQuickMs }
            }
        }

        // Always reserved (RUY-662): the row is 36 u high, empty or not, so the keys never move when the
        // message comes or goes. An empty row of width 0 was left out by the Column.
        Item {
            objectName: "pinMessageLine"
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.max(1, pinMessage.implicitWidth)   // a Column leaves out a zero-width row
            height: pad.messageHeight * pad.du
            Text {
                id: pinMessage
                objectName: "pinMessage"
                textFormat: Text.PlainText
                text: pad.locked ? qsTr("Too many attempts. Try again in %1 s.").arg(pad.lockSecs) : pad.message
                color: Theme.errorText
                font.pixelSize: Theme.typeCaption * pad.du
            }
        }

        GridView {
            id: keys
            objectName: "pinKeys"
            Accessible.role: Accessible.List
            Accessible.name: currentItem ? currentItem.Accessible.name : qsTr("Keypad")

            readonly property real key: pad.keySize * pad.du

            anchors.horizontalCenter: parent.horizontalCenter
            // A thousandth of a pixel over three cells: GridView counts its columns as floor(width / cellWidth), and at
            // a fitted `du` (3 * w) / w can round to just under 3, which made rows of two keys.
            width: cellWidth * 3 + 0.001   // token-ok: not a size, a rounding guard
            height: cellHeight * 4
            cellWidth: key + pad.keySpacing * pad.du
            cellHeight: key + pad.keySpacing * pad.du
            interactive: false
            keyNavigationEnabled: true
            focus: true
            model: ["1", "2", "3", "4", "5", "6", "7", "8", "9", "del", "0", "ok"]

            onCurrentIndexChanged: if (pad.shown) Sfx.navigate()
            Keys.onReturnPressed: pad.press(model[currentIndex])

            delegate: Item {
                id: keyCell
                required property int index
                required property string modelData
                readonly property bool focused: GridView.isCurrentItem && keys.activeFocus
                readonly property bool isAction: modelData === "del" || modelData === "ok"
                readonly property string caption: modelData === "del" ? qsTr("Del") : modelData === "ok" ? qsTr("OK") : modelData

                Accessible.role: Accessible.Button
                Accessible.name: caption

                width: keys.cellWidth
                height: keys.cellHeight

                Rectangle {
                    anchors.centerIn: parent
                    width: keys.key
                    height: keys.key
                    radius: width / 2
                    scale: keyCell.focused ? 1.1 : 1.0
                    Behavior on scale { NumberAnimation { duration: Theme.focusMs } }
                    color: keyCell.focused ? Theme.keyFocusFill : Theme.glass
                    border.width: keyCell.focused ? Theme.focusRingWidth * pad.du : 1
                    border.color: keyCell.focused ? Theme.focusRing : Theme.glassBorder
                    opacity: pad.locked || (keyCell.modelData === "ok" && pad.entered.length < pad.minDigits)
                        ? Theme.disabledOpacity : 1

                    Text {
                        anchors.centerIn: parent
                        text: keyCell.caption
                        width: keys.key * 0.88      // a caption is fitted, not elided (04 PIN pad)
                        horizontalAlignment: Text.AlignHCenter
                        fontSizeMode: Text.Fit
                        minimumPixelSize: Theme.typeCaption * pad.du   // "Tamam" at typeBody is 107 u wide on the console
                        color: Theme.text
                        font.pixelSize: (keyCell.isAction ? Theme.typeHeadline : Theme.typeTitle) * pad.du
                        font.weight: Theme.weightDemiBold
                    }
                }
            }
        }
    }

    Keys.onPressed: event => {
        if (event.key >= Qt.Key_0 && event.key <= Qt.Key_9) {
            press(String(event.key - Qt.Key_0))
        } else if (event.key === Qt.Key_Backspace) {
            press("del")
        } else if (event.key === Qt.Key_Enter || event.key === Qt.Key_Menu) {
            submit()
        } else if (BackKey.isBack(event.key)) {   // Backspace above deletes: it is not Back in a text field
            Sfx.back()
            if (entered.length > 0)
                press("del")
            else
                cancel()
        }
        event.accepted = true   // modal: nothing reaches the picker underneath
    }
}
