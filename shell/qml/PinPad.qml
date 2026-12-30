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
//                      A caller whose service refused the PIN asks again with what the service said (RUY-2128):
//                      collect(prompt, confirm, name, { message, lockSecs, admin }) opens on that message or that countdown.
//                      `admin` is the id of the admin whose PIN it is: collected(pin, admin) hands it back, and an answer
//                      to Profiles.askAdminLockout(admin) starts the countdown.
//   "collect-confirm"  collect(prompt, true): asks twice; on a mismatch shows "PINs don't
//                      match" and starts over.
//   "admin"            verifyAdmin(prompt, adminId): checks an admin's PIN with Profiles.verifyAdmin
//                      (the same service lockout as a sign-in) and answers verified(); a wrong PIN
//                      shows the attempts message, a lockout dims the pad and counts down, as in
//                      "verify" (RUY-499).
//                      approve() is the one way to have an admin's word for what the active profile asks: an admin's
//                      own profile gives it at once (verified(), no pad), anyone else enters an admin's PIN, and with no
//                      admin who can approve (`approvers`) it says so and answers cancelled().
//                      collectAdmin() asks the same for a caller whose service needs the PIN: collected(pin, adminId),
//                      nothing checked; false, and no pad, when nobody can approve. collectAdmin(id) opens the list on `id`.
//                      With several admins both ask first whose PIN it will be (RUY-2310): a list in the place of the
//                      keys, so a wrong try counts for the one who was chosen. Back on the empty pad returns to it.
//   "player"           verifyPlayer(profile, deviceId): checks a joining player's PIN with
//                      Profiles.verifyPin (never a sign-in; the lockout is the profile's, shared with
//                      sign-in) and answers verified(pin), for "Who's playing?" (RUY-628). Wrong PIN and
//                      lockout as in "admin". With a deviceId the pad line (the pad's icon and name) sits
//                      above the title; the other modes have none.
// In the collect, admin and player modes Back on an empty pad also emits cancelled() (after closed()).
// At a large UI size the pad is drawn in a smaller unit, `du`, so it lies between the top safe edge and the
// hint bar (04 §5.15, RUY-2126). The message alone keeps the window's unit: it is what has to be read (RUY-2495).
// The item must fill the screen.
FocusScope {
    id: pad

    property real u: 1
    readonly property bool shadeOnBand: true    // its keys may reach the band (04 §2 "Hint shade")
    property var profile: ({})
    property string entered: ""
    property string message: ""
    property bool busy: false
    // The id of the PIN try whose answer the pad waits for (admin and player modes, RUY-2376); 0: none. Closing the pad,
    // a new prompt and the list of admins forget it, so an answer counts only for the PIN that is on the pad.
    property int pinTry: 0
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

    // Who can approve what another profile asks: the admins with a PIN. The one place that says so; ruya-profiles refuses
    // an admin without one as well (VerifyAdmin).
    readonly property var approvers: Profiles.profiles.filter(p => p.role === "admin" && p.hasPin)
    property string adminFlow: ""      // approve() ("admin") or collectAdmin() ("collect") asks; "" for every other way in
    property bool listed: false        // ... and the admins were listed: the title names the one, Back returns to the list
    property bool choosing: false      // the list is up, in the place of the keys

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
    // collect modes: the PIN the user entered (and confirmed), and the id of the admin whose it is ("" when none was named).
    signal collected(string pin, string admin)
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
    readonly property string titleSentence: choosing ? qsTr("Whose PIN?") : namesProfile ? qsTr("Enter PIN for %1")
                                            : stage === 1 ? qsTr("Repeat the PIN") : prompt
    readonly property string titleName: choosing ? "" : namesProfile ? (profile.name ?? "") : stage === 1 ? "" : promptName

    // The pad's parts, in design px (times du).
    readonly property real dotSize: 22          // token-ok: component-local, 04 PIN pad
    readonly property real messageGlyph: 28     // token-ok: component-local, 04 PIN pad (FormSheet's line glyph)
    readonly property real keySize: 120         // token-ok: component-local, 04 PIN pad
    readonly property real keySpacing: 20       // token-ok: component-local, 04 PIN pad

    // The message's room, in pixels and never fitted: one line of its text, always reserved, so at the default safe area
    // the keys at a large UI size stay at least as large as at 100 % (04 §5.15). Two lines only where the window is too
    // narrow for the longest sentence the pad words in this language: the window and the language decide, never the
    // message that is up, so no key moves. The plate's `spaceXxs` above and below lies in the column's gaps.
    readonly property real titleCap: width * (1 - 2 * Theme.safeArea)      // the title's and the message's widest
    readonly property real messageChrome: (3 * Theme.spaceS + messageGlyph) * u     // the plate around the sentence
    readonly property real messageLine: Math.round(Theme.typeCaption * Theme.lineFactor * u)
    readonly property int messageLines: {
        const sentences = ["wrong-pin", "pin-required", "unknown-profile", "not-allowed", "failed"]     // all a PIN try answers
            .map(status => ProfileStatus.describe(status, 9, 0))
        sentences.push(lockoutText(999), qsTr("PINs don't match"), qsTr("Could not sign in (%1).").arg("failed"))
        return sentences.some(s => messageWidth(s) > titleCap - messageChrome - Theme.spaceS * u) ? 2 : 1   // a drawn line can be a little wider than measured
    }
    readonly property real messageRoom: messageLines * messageLine
    // The size is read so that a binding is evaluated again with the font: advanceWidth() alone does not do that.
    function messageWidth(sentence) {
        return messageMetrics.font.pixelSize > 0 ? messageMetrics.advanceWidth(sentence) : 0
    }

    function lockoutText(secs) {
        return qsTr("Too many attempts. Try again in %1 s.").arg(secs)
    }
    FontMetrics {
        id: messageMetrics
        font.pixelSize: Theme.typeCaption * pad.u
    }

    // The pad's height at `u` without that room, from the same numbers it is drawn with; `du` is `u` times what makes
    // the whole fit. `keysHeight` is the drawn height of the keys step.
    readonly property real padLineNatural: Math.max(Theme.iconM * u, nameProbe.implicitHeight)
    readonly property real naturalHeight: (padLineShown ? padLineNatural + Theme.spaceM * u : 0)
        + titleProbe.implicitHeight + (dotSize + 4 * (keySize + keySpacing) + 3 * Theme.spaceM) * u
    // The list of admins is not scaled: it shows fewer rows and scrolls.
    readonly property real keysFit: Theme.bandFit(height, u, naturalHeight, messageRoom)
    readonly property real keysHeight: naturalHeight * keysFit + messageRoom
    readonly property real fit: choosing ? 1 : keysFit
    readonly property real du: u * fit
    // Where the title of the keys step starts; the list's starts there too (04 "PIN pad").
    readonly property real keysTop: (height - keysHeight) / 2 + Theme.bandShift(height, u, keysHeight)

    // Closed from outside, as with Back, whatever is typed.
    function giveUp() {
        if (!shown)
            return
        entered = ""
        firstEntry = ""
        cancel()
    }
    // The screen saver starts (T-202): a PIN pad never stays up, half typed, behind it.
    Connections {
        target: IdleClock
        function onSaverStarted() { pad.giveUp() }
    }
    // A PIN that somebody's action asks for is asked of nobody else (RUY-2128). Not a sign-in (verify) nor a joining player's
    // own PIN (player): those are about the profile they name, whoever is signed in.
    Connections {
        target: Profiles
        function onPersonChanged() {
            if (!["verify", "player"].includes(pad.mode))
                pad.giveUp()
        }
    }

    // What every step with the keys starts with.
    function showKeys(newMode) {
        mode = newMode
        choosing = false
        stage = 0
        firstEntry = ""
        entered = ""
        message = ""
        busy = false
        pinTry = 0
        keys.currentIndex = 0
        shown = true
        keys.forceActiveFocus()
    }
    // The keys for a PIN the caller names in a prompt; `id`: the admin whose PIN it is ("" for none).
    function ask(newMode, promptText, name, id) {
        prompt = promptText
        promptName = name
        adminId = id
        profile = {}
        lockSecs = 0
        showKeys(newMode)
    }
    // No admin was asked for, or not any more: the next way in starts from nothing.
    function forgetAdmins() {
        adminFlow = ""
        listed = false
        adminId = ""
    }

    function collect(promptText, confirm, name, options) {
        const o = options ?? {}
        forgetAdmins()
        ask(confirm ? "collect-confirm" : "collect", promptText, name ?? "", o.admin ?? "")
        message = o.message ?? ""
        lockSecs = o.lockSecs ?? 0
        if (locked || message !== "") {
            Sfx.error()
            shakeDots()
        }
    }

    function approve() {
        if ((Profiles.active.role ?? "") === "admin")
            verified("")
        else if (!askAdmin("admin", ""))
            nobodyApproves()
    }

    function collectAdmin(first) {
        return askAdmin("collect", first ?? "")
    }

    // One admin who can approve: the keys at once. Several: whose PIN it will be, first. None: false, and nothing opens.
    function askAdmin(flow, first) {
        forgetAdmins()
        if (approvers.length === 0)
            return false
        adminFlow = flow
        if (approvers.length === 1)
            ask(flow, qsTr("Enter an admin's PIN"), "", approvers[0].id)
        else
            showAdmins(approvers.some(p => p.id === first) ? first : "", true)
        return true
    }

    function nobodyApproves() {
        Sfx.error()
        Notifications.show(ProfileStatus.describe("not-allowed", 0, 0), "error")
        if (shown)
            cancel()
        else
            cancelled()
    }

    // The list of who can approve, on the row of `id` (the first one without it). `take`: with the focus; false when the
    // profiles changed under something that has it.
    function showAdmins(id, take) {
        mode = adminFlow
        listed = true
        choosing = true
        adminId = ""
        pinTry = 0
        entered = ""
        message = ""
        lockSecs = 0
        busy = false
        shown = true
        fillAdmins(id, take)
    }
    function fillAdmins(id, take) {
        const before = adminList.currentIndex
        adminIds.sync(approvers.map(p => p.id))
        adminList.forceLayout()
        const at = adminIds.indexOf(id)
        adminList.currentIndex = at >= 0 ? at : id === "" ? 0 : Math.min(before, adminIds.count - 1)
        focusAdmin(take)
    }

    function chooseAdmin(id) {
        const admin = approvers.find(p => p.id === id)
        if (!admin)
            return
        ask(adminFlow, qsTr("Enter %1's PIN"), admin.name, id)
        Profiles.askAdminLockout(id)    // the service alone knows, from a sign-in too; the answer is onAdminLockout
    }

    // The profiles changed while an admin's PIN is asked: nobody who can't approve any more is listed or asked. A PIN half
    // typed for one who is gone never goes to another: who it is, is asked again.
    onApproversChanged: {
        if (!shown || adminFlow === "")
            return
        const had = activeFocus
        const asked = approvers.find(p => p.id === adminId)
        if (approvers.length === 0)
            nobodyApproves()
        else if (choosing)
            fillAdmins(focusedAdmin, had)
        else if (!asked)
            showAdmins("", had)
        else if (listed)
            promptName = asked.name
    }

    function verifyAdmin(promptText, id) {
        forgetAdmins()
        ask("admin", promptText, "", id)
    }

    function verifyPlayer(p, device) {
        forgetAdmins()
        if (p.id !== profile.id)
            lockSecs = 0                // the countdown belongs to the profile that was locked
        profile = p
        deviceId = device ?? ""
        showKeys("player")
    }

    function open(p) {
        forgetAdmins()
        if (p.id !== profile.id)
            lockSecs = 0                // the countdown belongs to the profile that was locked
        profile = p
        showKeys("verify")
    }

    function close() {
        const had = activeFocus
        shown = false
        entered = ""                   // a half-typed PIN never outlives the pad (sign-out, the screen saver)
        firstEntry = ""
        pinTry = 0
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
        const admin = adminId
        entered = ""
        close()                        // first: the caller may open the pad again from collected()
        collected(pin, admin)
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
            pinTry = Profiles.verifyAdmin(adminId, entered)
        } else if (mode === "player") {
            busy = true
            pinTry = Profiles.verifyPin(profile.id, entered)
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
        function onVerifyAdminFinished(id, status, attemptsLeft, retryAfterSecs, tryId) {
            if (tryId !== pad.pinTry)       // another caller's answer, or one to a try the pad forgot
                return
            pad.pinTry = 0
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
        function onAdminLockout(id, retryAfterSecs) {
            if (!pad.shown || id !== pad.adminId || retryAfterSecs === 0)
                return
            pad.entered = ""
            pad.lockSecs = retryAfterSecs
        }
    }

    Connections {
        target: Profiles
        function onPinVerified(id, status, attemptsLeft, retryAfterSecs, tryId) {
            if (tryId !== pad.pinTry)
                return
            pad.pinTry = 0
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
        // The list hangs under the title where the keys step has it, and moves up only as far as a long one must.
        anchors.verticalCenterOffset: pad.choosing
            ? Math.max(Theme.bandTop(pad.height), Math.min(pad.keysTop, Theme.bandBottom(pad.height, pad.u) - height)) - (pad.height - height) / 2
            : Theme.bandShift(pad.height, pad.u, height)
        spacing: Theme.spaceM * pad.du

        // The title is one line, at most the safe width (04 "PIN pad"). Only the name in it is cut (an ellipsis
        // inside it), so the instruction stays whatever the language puts after the name ("%1 için PIN
        // girin"): `frameMetrics` measures the sentence around an empty name and `nameMetrics` fits the name
        // into what is left. A Turkish sentence puts no suffix on "%1". The accessible name is the whole title.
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
            elideWidth: Math.max(0, pad.titleCap - frameMetrics.advanceWidth)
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
            width: Math.min(implicitWidth, pad.titleCap)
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

        // Whose PIN (RUY-2310): the admins as Settings lists profiles, in the profile list's order.
        WholeRowsList {
            id: adminList
            objectName: "pinAdmins"
            Accessible.role: Accessible.List
            Accessible.name: pad.titleSentence
            visible: pad.choosing
            anchors.horizontalCenter: parent.horizontalCenter
            width: 3 * Theme.cardProfileWidth * pad.u
            spacing: Theme.spaceS * pad.u
            rowHeight: Theme.rowHeight * pad.u
            peek: Theme.spaceXl * pad.u
            room: Theme.bandBottom(pad.height, pad.u) - Theme.bandTop(pad.height) - titleProbe.implicitHeight - content.spacing
            shown: pad.shown && pad.choosing
            model: IdModel { id: adminIds }

            delegate: SettingRow {
                id: adminRow
                required property int index
                required property string itemId
                readonly property var admin: pad.approvers.find(p => p.id === itemId)
                objectName: "pinAdmin_" + itemId
                kind: "item"
                width: adminList.width
                height: adminList.rowHeight
                u: pad.u
                personName: admin?.name ?? ""
                personColor: admin?.tint ?? "transparent"
                personPicture: admin?.picture ?? ""
                label: admin?.name ?? ""
                opacity: index === adminList.peekIndex && !activeFocus ? Theme.peekOpacity : 1
                onActivated: pad.chooseAdmin(itemId)
            }
        }

        Row {
            id: dots
            objectName: "pinDots"
            visible: !pad.choosing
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

        // Always reserved (RUY-662), so the keys never move when the message comes or goes. The `error` glyph and the
        // sentence as on a form sheet's line (RUY-2128), on an opaque plate: the page behind the scrim would be read
        // through them.
        Item {
            objectName: "pinMessageLine"
            visible: !pad.choosing
            anchors.horizontalCenter: parent.horizontalCenter
            width: pad.titleCap
            height: pad.messageRoom

            Rectangle {
                id: messagePlate
                objectName: "pinMessagePlate"
                readonly property real inset: Theme.spaceS * pad.u
                // Around what is drawn: the text's box is the whole room, its words stand in the middle of it.
                x: (pinMessage.width - words) / 2
                anchors.verticalCenter: parent.verticalCenter
                readonly property real words: Math.ceil(pinMessage.contentWidth)
                visible: pinMessage.text !== ""
                width: visible ? pinMessage.x + words + inset : 0
                height: pinMessage.lineCount * pad.messageLine + 2 * Theme.spaceXxs * pad.u
                radius: Theme.radiusS * pad.u
                color: Theme.panel

                Icon {
                    objectName: "pinMessageGlyph"
                    x: messagePlate.inset
                    anchors.verticalCenter: parent.verticalCenter
                    name: "error"
                    u: pad.u
                    size: pad.messageGlyph
                    color: Theme.errorText
                }
            }
            Text {
                id: pinMessage
                objectName: "pinMessage"
                x: messagePlate.inset + (pad.messageGlyph + Theme.spaceS) * pad.u
                anchors.verticalCenter: parent.verticalCenter
                // Never from its own text: a width from implicitWidth stays the last sentence's with Fedora's Qt, and one
                // from FontMetrics cuts the sentence with Windows' Qt.
                width: Math.max(1, parent.width - x - messagePlate.inset)
                horizontalAlignment: Text.AlignHCenter
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                maximumLineCount: pad.messageLines
                elide: Text.ElideRight
                lineHeight: pad.messageLine
                lineHeightMode: Text.FixedHeight
                verticalAlignment: Text.AlignVCenter
                Accessible.role: Accessible.StaticText
                Accessible.name: text
                text: pad.locked ? pad.lockoutText(pad.lockSecs) : pad.message
                color: Theme.text
                font.pixelSize: Theme.typeCaption * pad.u
            }
        }

        GridView {
            id: keys
            objectName: "pinKeys"
            visible: !pad.choosing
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

            onCurrentIndexChanged: if (pad.shown && activeFocus) Sfx.navigate()
            // Once per press: the A that chose an admin, still held, types nothing on the key it lands on.
            Keys.onReturnPressed: event => ControlState.once(event, () => pad.press(model[currentIndex]))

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

    property string focusedAdmin: ""    // whose row has the focus: the list finds it again when the profiles change
    function focusAdmin(take) {
        focusedAdmin = adminIds.get(adminList.currentIndex).itemId
        if (take) {
            adminList.currentItem.forceActiveFocus()
        } else {                            // it has it when the pad gets the focus back
            adminList.currentItem.focus = true
            adminList.focus = true
        }
    }
    function moveAdmin(by) {
        const to = adminList.currentIndex + by
        if (to < 0 || to >= adminList.count)
            return
        Sfx.navigate()
        adminList.currentIndex = to
        focusAdmin(true)
    }

    Keys.onPressed: event => {
        if (choosing) {
            if (BackKey.isBackOrBackspace(event.key))
                ControlState.once(event, () => { Sfx.back(); cancel() })
            else if (event.key === Qt.Key_Up || event.key === Qt.Key_Down)
                moveAdmin(event.key === Qt.Key_Up ? -1 : 1)
        } else if (event.key >= Qt.Key_0 && event.key <= Qt.Key_9) {
            press(String(event.key - Qt.Key_0))
        } else if (event.key === Qt.Key_Backspace) {
            press("del")
        } else if (event.key === Qt.Key_Enter || event.key === Qt.Key_Menu) {
            submit()
        } else if (BackKey.isBack(event.key)) {   // Backspace above deletes: it is not Back in a text field
            if (entered.length > 0) {
                Sfx.back()
                press("del")
            } else {                    // a held Back stops here: it never deletes and then leaves
                ControlState.once(event, () => { Sfx.back(); if (listed) showAdmins(adminId, true); else cancel() })
            }
        }
        event.accepted = true   // modal: nothing reaches the picker underneath
    }
}
