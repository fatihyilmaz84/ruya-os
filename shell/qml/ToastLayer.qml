pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Toast stack at the top right, below the header. Never takes focus and never accepts
// input, so it can sit above pages without touching the focus chain.
Item {
    id: layer

    property real u: 1
    property real marginX: 0
    property real marginY: 0
    // Where the stack ends at the latest: the top of the hint shade, or the bottom safe margin where there is none.
    property real clearBottom: height - marginY
    // The status tray stands at the top right: the cards start under it.
    property bool underTray: !compact

    readonly property int visibleCount: list.count - waitingCount
    // The cards that do not fit above `clearBottom` wait behind the ones shown (`fit`).
    property int waitingCount: 0
    property real shownHeight: 0
    readonly property real cardWidth: 600 * u      // the full card; over an app it is 480 u

    // When not everything fits, the cards go in the order of their rank (Notifications.rank): the console's one sticky
    // toast says it is about to restart, which must never be hidden, and a critical one does not wait behind the others.
    // A card one displaces keeps its time (the centre has it).
    function urgentFirst(limit, chip) {
        let height = 0
        for (let i = 0; i < list.count; ++i)
            height += (list.itemAtIndex(i)?.height ?? limit) + (i > 0 ? list.spacing : 0)
        if (list.count <= Notifications.maxVisible && height + (!compact && Notifications.pendingCount > 0 ? chip : 0) <= limit)
            return
        for (let rank = 0, front = 0; rank < 3; ++rank) {
            for (let i = front; i < list.count; ++i) {
                if (Notifications.rank(Notifications.model.get(i)) === rank)
                    Notifications.model.move(i, front++, 1)
            }
        }
        list.forceLayout()
        list.positionViewAtBeginning()
    }

    // Which cards show: as many as fit above `clearBottom`, with the chip under them and their footers,
    // and always the first. A card's time starts when it is first shown. Called later (Qt.callLater), once the
    // list has placed what changed.
    function fit() {
        list.forceLayout()
        const limit = clearBottom - list.y
        const chip = overflow.height + Theme.spaceS * u
        urgentFirst(limit, chip)
        let top = 0
        let bottom = 0
        let shown = 0
        for (let i = 0; i < list.count; ++i) {
            const card = list.itemAtIndex(i)
            if (!card)
                break
            const more = !compact && (i < list.count - 1 || Notifications.pendingCount > 0)
            if (i > 0 && (i >= Notifications.maxVisible || top + card.height + (more ? chip : 0) > limit))
                break
            card.fits = true
            card.started = true
            bottom = top + card.height
            top = bottom + list.spacing
            ++shown
        }
        for (let j = shown; j < list.count; ++j) {
            const waiting = list.itemAtIndex(j)
            if (waiting)
                waiting.fits = false
        }
        shownHeight = bottom
        waitingCount = list.count - shown
    }
    onHeightChanged: Qt.callLater(fit)
    onClearBottomChanged: Qt.callLater(fit)
    Connections {
        target: Notifications
        function onPendingCountChanged() { Qt.callLater(layer.fit) }
        function onMaxVisibleChanged() { Qt.callLater(layer.fit) }
    }

    // A game controller was plugged in, paired or lost (T-260). The Shell tells it about every key
    // so that "disconnected" is shown only for a pad that was in use.
    readonly property ControllerToasts controllerToasts: ControllerToasts {
        objectName: "controllerToasts"
    }
    function noteInput() { controllerToasts.noteInput() }

    // A connected Bluetooth device's battery is low (once per crossing, Bluetooth.batteryLow).
    Connections {
        target: Bluetooth
        function onBatteryLow(id, name, percent, kind, family) {
            // The alias the player knows (with the end of the address when two devices share it), not the
            // name the service sent along.
            const wanted = String(id).toLowerCase()
            const paired = Bluetooth.devices.find(d => d.id.toLowerCase() === wanted)
            const parts = paired ? DeviceIcons.shownParts(Bluetooth.devices, paired) : { name: DeviceIcons.plain(name), tail: "" }
            Notifications.showNamed(NamedToasts.batteryLow, Notifications.namedWithTail(parts.name, parts.tail, 30), "warning", "",
                                    DeviceIcons.iconFor(kind, family), qsTr("%1% left").arg(percent), { source: "devices" })
        }
    }

    // A controller (UPower) is discharging at 15 % or less (once per crossing, Batteries.batteryLow).
    // This is the only low-battery toast for controllers: Bluetooth.batteryLow skips them. The low
    // battery of the only controller is critical (RUY-413): it breaks through "Don't interrupt games".
    Connections {
        target: Batteries
        function onBatteryLow(id, name, percent, family, model) {
            Notifications.show(qsTr("Controller battery low"), "warning", "", DeviceIcons.iconFor("controller", family, model),
                               qsTr("%1 · %2%").arg(DeviceIcons.padName(id, name, family)).arg(percent),
                               { source: "devices", urgency: Bluetooth.gamepads.length <= 1 ? "critical" : "normal" })
        }
    }

    // A drive's SMART says it is failing (once per drive and boot, DriveHealth.failing): the one drive
    // notice that is not about plugging. The action opens Settings > System, where Device health says
    // which drive (RUY-737).
    Connections {
        target: DriveHealth
        function onFailing(model) {
            Notifications.show(qsTr("A drive is failing"), "warning", "", "warning",
                               model !== "" ? qsTr("Back up your saves · %1").arg(model) : qsTr("Back up your saves"),
                               { source: "devices", actions: [{ id: "settings:system", label: qsTr("Open Settings") }] })
        }
    }

    // A drive was plugged in (once per drive and insert, when its volumes are in the list; a stick
    // with several partitions names the first and counts the rest): GameDriveAway words it, as it knows whether games are back
    // with it. And an eject finished. Nothing on the drive is opened or run.
    Connections {
        target: Storage
        function onDriveAdded(drive, label, volumeCount) {
            GameDriveAway.arrived(drive, label, volumeCount)
        }
        function onFinished(op, id, status) {
            if (op === "eject" && status === "ok")
                Notifications.show(qsTr("Safe to remove"), "success", "", "usb", "", { source: "devices" })
        }
    }

    // Over a game or an app that is not the console's own (02-shell 1.5) the toast is the compact variant: 480 u, title only, at the safe
    // area (there is no top bar over an app), under the status tray while the Hub shows that.
    readonly property bool compact: Notifications.appInFront

    ListView {
        id: list
        objectName: "toastList"
        anchors {
            right: parent.right; rightMargin: layer.marginX
            top: parent.top; topMargin: layer.marginY + (layer.underTray ? Theme.spaceXxxl * layer.u : 0)
        }
        width: layer.compact ? 480 * layer.u : layer.cardWidth
        onCountChanged: Qt.callLater(layer.fit)
        onYChanged: Qt.callLater(layer.fit)          // the Hub opened or closed over an app: other cards may fit
        height: Notifications.maxVisible * 200 * layer.u
        spacing: Theme.spaceS * layer.u
        interactive: false
        keyNavigationEnabled: false
        activeFocusOnTab: false
        model: Notifications.model

        add: Transition {
            ParallelAnimation {
                NumberAnimation { property: "opacity"; from: 0; to: 1; duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap }
                NumberAnimation { property: "x"; from: Theme.pageSlide * layer.u; to: 0; duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap }
            }
        }
        remove: Transition {
            NumberAnimation { property: "opacity"; to: 0; duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap }
        }
        // A card that is moved, or pushed aside, while it still comes in: the list stops its `add` where it is, so
        // these finish it too (the durations are 0 under reduced motion).
        component Settle: Transition {
            NumberAnimation { property: "y"; duration: Theme.focusMs; easing.type: Easing.OutCubic }
            NumberAnimation { property: "opacity"; to: 1; duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap }
            NumberAnimation { property: "x"; to: 0; duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap }
        }
        move: Settle {}
        displaced: Settle {}

        delegate: Item {
            id: toast
            required property int toastId
            required property string text
            required property string kind
            required property string iconText
            required property string iconName
            required property string detail
            required property string footer
            required property string footerAction
            required property string footerIcon
            required property bool sticky
            required property string subject
            required property string detailSubject
            required property string about           // "person", "guest" or "" (Notifications.personRoles)
            required property string personId
            required property string personTint
            required property string personPicture

            readonly property color accent: Theme.toastColor(kind)
            readonly property bool compact: layer.compact
            readonly property bool hasDetail: !compact && detail !== ""
            // A sticky toast keeps its footer over an app too: a title-only restart notice would not say how to wait.
            readonly property bool hasFooter: footer !== "" && (!compact || sticky)
            // A sticky toast over an app (the restart notice) is never cut off: its title may wrap to two
            // lines and its footer spans the card's full inner width.
            readonly property bool fullSticky: compact && sticky
            readonly property real pad: Theme.spaceM * layer.u
            readonly property real badgeFull: 64 * layer.u
            readonly property real badgeSize: compact ? 48 * layer.u : badgeFull
            // A toast about a person has their disc as its badge and the status small over its edge (04 §5.19). The
            // look is the record's as it is now; somebody who is gone from the list meanwhile has the letter.
            readonly property bool personal: about !== ""
            readonly property var record: personId === "" ? null : Profiles.profiles.find(p => p.id === personId) ?? null
            // An error or a warning says the next step in its detail, so it wraps (to three lines) rather than be
            // cut; a detail with a name in it stays one line, as every info and success detail does.
            readonly property bool canWrap: detail !== "" && (kind === "error" || kind === "warning") && detailSubject === ""
            readonly property bool detailWraps: hasDetail && canWrap
            readonly property int detailLines: detailWraps ? detailText.lineCount : 1
            // The card: 112 u with or without a detail, 80 u compact; a wrapped detail adds its further lines,
            // a footer its own.
            readonly property real baseHeight: (compact ? 80 : 112) * layer.u
                + (detailLines > 1 ? detailText.contentHeight * (detailLines - 1) / detailLines : 0)
            // A card whose full form wraps takes twice as long to read. Decided once, when the card arrives: a change
            // between the compact and the full form neither restarts its time nor changes it.
            property int lifeMs: 0
            Component.onCompleted: {
                lifeMs = (fullForm.lineCount > 1 ? 2 : 1) * Notifications.durationMs
                Qt.callLater(layer.fit)
            }
            onHeightChanged: Qt.callLater(layer.fit)
            // The detail as the full card lays it out, never drawn.
            Text {
                id: fullForm
                visible: false
                width: layer.cardWidth - toast.badgeFull - 3 * toast.pad
                text: toast.canWrap ? toast.detail : ""
                textFormat: Text.PlainText
                font.pixelSize: Theme.typeCaption * layer.u
                wrapMode: Text.Wrap
                maximumLineCount: 3
            }
            // Set by `fit`: shown, and its time has started.
            property bool fits: false
            property bool started: false
            visible: fits
            // The hook for a source's art as the badge (T-246, planned): nothing is built on it yet.
            property string badgeSource: ""

            width: list.width
            height: hasFooter ? footerRow.y + footerRow.implicitHeight + Theme.spaceS * layer.u : baseHeight

            GlassShadow {
                objectName: "toastShadow"
                z: -1                   // behind the toast's own fill
                anchors.fill: parent
                u: layer.u
                radius: card.radius
                kind: "panel"
            }
            Rectangle {
                id: card
                objectName: "toastCard"
                anchors.fill: parent
                radius: Theme.radiusL * layer.u
                color: Theme.toastBackground
            }
            GlassRim {                  // the card is flat: the lit rim, no sheen (RUY-2370)
                objectName: "toastRim"
                anchors.fill: parent
                radius: card.radius
                line: Theme.hairlineAt(layer.u)
            }

            Rectangle {
                id: badge
                objectName: "toastBadge"
                x: toast.pad
                y: (toast.baseHeight - height) / 2
                width: toast.badgeSize
                height: width
                radius: width / 2
                color: toast.personal ? "transparent" : Theme.toastBadgeFill(toast.kind)
                Accessible.role: Accessible.StaticText
                Accessible.name: Notifications.kindWord(toast.kind)

                PersonDisc {
                    objectName: "toastPerson"
                    visible: toast.personal
                    width: parent.width
                    name: toast.subject
                    fill: toast.record?.tint ?? (toast.personTint || "transparent")
                    picture: toast.personId === "" ? toast.personPicture : toast.record?.picture ?? ""
                    guest: toast.about === "guest"
                }

                // Where the status glyph stands: the whole badge, or on a person a small dot of the card's colour, 8 u
                // out over the disc's bottom right edge.
                Rectangle {
                    objectName: "toastMark"
                    readonly property real out: toast.personal ? Theme.spaceXs * layer.u : 0
                    width: toast.personal ? (toast.compact ? 24 : 32) * layer.u : parent.width
                    height: width
                    radius: width / 2
                    x: parent.width - width + out
                    y: parent.height - height + out
                    color: toast.personal ? Theme.toastBackground : "transparent"

                    Icon {
                        id: glyph
                        objectName: "toastIcon"
                        anchors.centerIn: parent
                        u: layer.u
                        size: toast.personal ? (toast.compact ? 24 : 32) : toast.compact ? 32 : Theme.iconM
                        // A device icon wins over the kind's default; a text character (iconText) replaces both.
                        visible: name !== ""
                        name: toast.iconName !== "" ? toast.iconName
                            : toast.iconText !== "" ? "" : Notifications.kindGlyph(toast.kind)
                        color: toast.accent
                    }
                    Text {
                        anchors.centerIn: parent
                        visible: toast.iconName === "" && toast.iconText !== ""
                        text: toast.iconText
                        color: toast.accent
                        font.pixelSize: Theme.typeHeadline * layer.u
                        font.weight: Theme.weightDemiBold
                    }
                }
            }

            Column {
                id: texts
                x: badge.x + badge.width + toast.pad
                width: toast.width - x - toast.pad
                y: toast.fullSticky ? Math.max(Theme.spaceS * layer.u, (toast.baseHeight - height) / 2) : (toast.baseHeight - height) / 2
                Item {
                    objectName: "toastTitle"      // the title line; its Text is "toastText" (the toast's own words)
                    width: parent.width
                    height: titleText.implicitHeight
                    NamedText {
                        id: titleText
                        objectName: "toastText"
                        width: parent.width
                        words: toast.text
                        subject: toast.subject
                        color: Theme.text
                        font.pixelSize: Theme.typeBody * layer.u
                        font.weight: Theme.weightDemiBold
                        wrapMode: toast.fullSticky ? Text.Wrap : Text.NoWrap
                        maximumLineCount: toast.fullSticky ? 2 : 1
                    }
                }
                NamedText {
                    id: detailText
                    objectName: "toastDetail"
                    visible: toast.hasDetail
                    width: parent.width
                    words: toast.detail
                    subject: toast.detailSubject
                    color: Theme.textDim
                    font.pixelSize: Theme.typeCaption * layer.u
                    wrapMode: toast.detailWraps ? Text.Wrap : Text.NoWrap
                    maximumLineCount: toast.detailWraps ? 3 : 1
                }
            }

            // A sticky instruction ("Press any button to wait"), or where the item's actions are ("In Notifications:
            // Restart now", with the bell: RUY-413), under the text column.
            Row {
                id: footerRow
                objectName: "toastFooter"
                visible: toast.hasFooter
                x: toast.fullSticky ? toast.pad : texts.x
                y: texts.y + texts.height + Theme.spaceM * layer.u      // the footer starts 24 u under the text column
                width: toast.width - x - toast.pad
                spacing: Theme.spaceS * layer.u
                ButtonGlyph {
                    id: footerGlyph
                    visible: toast.footerAction !== ""
                    action: toast.footerAction
                    u: layer.u
                }
                Icon {
                    id: footerBell
                    objectName: "toastFooterIcon"
                    visible: toast.footerIcon !== "" && toast.footerAction === ""
                    anchors.verticalCenter: parent.verticalCenter
                    name: toast.footerIcon
                    size: 32
                    u: layer.u
                    color: Theme.text
                }
                Text {
                    objectName: "toastFooterText"
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - (footerGlyph.visible ? footerGlyph.width + parent.spacing : 0)
                                        - (footerBell.visible ? footerBell.width + parent.spacing : 0)
                    text: toast.footer
                    textFormat: Text.PlainText
                    color: Theme.text
                    font.pixelSize: Theme.typeCaption * layer.u
                    elide: Text.ElideRight
                    maximumLineCount: 1
                }
            }

            Timer {
                interval: toast.lifeMs
                running: !toast.sticky && toast.started
                onTriggered: Notifications.dismiss(toast.toastId)
            }
        }
    }

    // The toasts waiting behind the ones on screen, while the shell is in front.
    Rectangle {
        id: overflow
        objectName: "toastOverflow"
        readonly property int count: Notifications.pendingCount + layer.waitingCount
        visible: count > 0 && !Notifications.appInFront
        anchors.right: list.right
        y: list.y + layer.shownHeight + Theme.spaceS * layer.u
        height: 56 * layer.u
        width: chipRow.implicitWidth + 2 * Theme.spaceM * layer.u
        radius: height / 2
        color: Theme.toastBackground
        GlassShadow { z: -1; anchors.fill: parent; u: layer.u; radius: overflow.radius; kind: "pill" }
        GlassLayers { anchors.fill: parent; u: layer.u; radius: overflow.radius; grain: false }
        Row {
            id: chipRow
            anchors.centerIn: parent
            spacing: Theme.spaceS * layer.u
            Icon { name: "notifications"; size: 32; u: layer.u; color: Theme.textDim }
            Text {
                objectName: "toastOverflowText"
                text: qsTr("%n more in Notifications", "", overflow.count)
                color: Theme.text
                font.pixelSize: Theme.typeCaption * layer.u
            }
        }
    }
}
