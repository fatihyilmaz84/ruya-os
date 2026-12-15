pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The ROM access picker (ADR-048 A11.3, 04 §5.6 "The ROM door's shell surfaces", RUY-1766): what an app's ROM request
// of scope `pick` asks the player, and a `hash` that several of the player's entries match (AccessCard reads that and
// RomDoorHost hands the request over with the matches and systems it read: `severalHash`). RomDoorHost shows it over that app, one request at a time,
// only while the app is in front, as the access card. Picking is the consent: Accept on a game answers
// `AnswerAccess(request, "once", [id])` at once (never stored: a pick has no key, and a hash picker offers no Always,
// so the player is asked again each time); `several` lets the player choose up to 256 (MAX_PER_INSTANCE) and share
// them together. Back and Guide answer `cancel` (stores nothing; both Back and a deny count toward the service's three
// refusals of the app's instance, Platform1.xml). Each answer goes to Platform.answerAccess(requestId, ...), which sends
// it once (the request is `answering` then: the host hides the picker); an answer the service could not take
// (`failed`, the request stays open) shows the picker again with "Couldn't send your answer. Try again." and the
// player's choice kept.
//
// A `pick` reads its own words when the host hands it over (`request`, the access request the host chose, the one
// thing of Platform's queue the picker reads), once per request: GameData.systemCounts() (the system's name)
// and every page of `listEntries({ system }, offset, 500)` (offset += 500 until a page comes back short), before
// anything shows; each reply is taken only by its call number. A hash picker reads nothing: the access card's read
// (every match, and the systems) is handed over. The order is the service's (title, then id); the search filters what the shell holds. A failed list is the
// error message (Try again reads again); no entry is the empty message (Cancel only: the import is RUY-1740's).
//
// The host's side: request, requestId, seq, appId, pending, ready, allowed, appName, shown, present(), modalHints, as
// AccessCard's.
//
// Modal: every key is taken, but Guide (`guideKey`), which answers `cancel` and goes on to the Shell (the Hub opens).
FocusScope {
    id: picker

    property real u: 1
    property bool shown: false
    property string appName: ""
    property var guideKey: null      // function (key) -> bool
    // The current hash request that several entries match, with what the access card read for it (the host's):
    // { request, matches, systems }, or null.
    property var severalHash: null
    // The active profile keeps no choice (the host's rule, RomDoorHost.guestSeat).
    property bool guest: false

    // ---- the host's side ----
    property var request: ({})
    readonly property string requestId: request.request ?? ""
    readonly property real seq: request.seq ?? 0
    readonly property string appId: request.app ?? ""
    function takes(r) {
        return r.scope === "pick" || (r.scope === "hash" && (r.request ?? "") !== "" && severalHash !== null
                                      && severalHash.request === r.request)
    }
    readonly property bool pending: requestId !== "" && takes(request)
    readonly property bool ready: requestId !== "" && readyId === requestId
    readonly property bool allowed: requestId !== "" && request.profile === Profiles.activeProfile

    // ---- the words: the request and what was read for it, kept together when the reads are in ----
    property string readyId: ""
    property var asked: ({})
    property var entries: []         // GameData's entries, in the service's order
    property var byId: ({})
    property string listStatus: ""   // "ok", or the failed list's status word ("Details: %1")
    property var systems: null       // GameData.systemCounts() rows, null when it failed
    property bool failedAnswer: false

    readonly property bool hash: asked.scope === "hash"
    readonly property bool several: asked.scope === "pick" && asked.several === true
    // "list", "empty" or "error".
    readonly property string kind: listStatus !== "ok" ? "error" : entries.length === 0 ? "empty" : "list"
    readonly property bool message: kind !== "list"
    readonly property string systemName: {
        const id = asked.system ?? ""
        const s = (systems ?? []).find(row => row.id === id)
        return s ? s.name : id
    }
    // A hash picker names the game (its versions share a title; the first in the service's order otherwise).
    readonly property string gameTitle: entries.length > 0 ? (entries[0].title ?? "") : systemName

    // ---- the search (a `pick` of more than 12 entries) ----
    readonly property int searchAbove: 12
    readonly property bool searchShown: !hash && kind === "list" && entries.length > searchAbove
    property string filter: ""
    readonly property var ids: entries.map(e => e.id)
    readonly property var shownIds: {
        const q = SearchText.normalize(filter)
        if (q === "")
            return ids
        return entries.filter(e => SearchText.contains(e.title ?? "", q)).map(e => e.id)
    }
    function applyFilter(text) {
        filter = (text ?? "").trim()
        list.currentIndex = 0
        list.firstRow = 0
        list.keepInView()
        if (shownIds.length > 0)
            focusRow()
        else
            searchRow.forceActiveFocus()
    }

    // ---- several: the chosen entries ----
    readonly property int maxChosen: 256        // MAX_PER_INSTANCE (Platform1.xml, RequestRomAccess "pick")
    property var chosen: ({})
    readonly property int chosenCount: Object.keys(chosen).length
    function toggle(id) {
        const next = Object.assign({}, chosen)
        if (next[id] === true) {
            delete next[id]
        } else if (chosenCount >= maxChosen) {
            Sfx.error()
            return
        } else {
            next[id] = true
        }
        Sfx.select()
        chosen = next
    }

    // ---- reading ----
    readonly property int pageSize: 500      // ListEntries' cap
    property real listCall: 0
    property real systemsCall: 0
    property var readEntries: []
    property string readStatus: ""
    property var readSystems: null
    property var readFilter: ({})
    property string readFor: ""
    // Once per request (as AccessCard: it reads `request` itself, never a derived property, and a request becomes the
    // picker's either when the host hands it over or when the access card has read a hash's several matches).
    function read() {
        const r = picker.request
        const id = takes(r) ? (r.request ?? "") : ""
        if (readFor === id)
            return
        readFor = id
        readAll(r)
    }
    function readAll(r) {
        listCall = 0
        systemsCall = 0
        readEntries = []
        readStatus = ""
        readSystems = null
        if (readFor === "")
            return
        if (r.scope === "hash") {               // the access card's read
            readEntries = severalHash.matches
            readSystems = severalHash.systems
            readStatus = "ok"
            settle()
            return
        }
        readFilter = { system: r.system }
        listCall = GameData.listEntries(readFilter, 0, pageSize)
        systemsCall = GameData.systemCounts()
    }
    // Try again (the error message): the same request read again; the message stays up until the reads are in.
    function retry() {
        Sfx.select()
        readAll(picker.request)
    }
    function settle() {
        if (listCall !== 0 || systemsCall !== 0)
            return
        // `request` and the id that was read, never a derived property (they may lag while it changes).
        const fresh = readyId !== readFor
        asked = picker.request
        entries = readEntries
        const map = {}
        for (const e of readEntries)
            map[e.id] = e
        byId = map
        listStatus = readStatus
        systems = readSystems
        if (fresh) {
            filter = ""
            chosen = ({})
            failedAnswer = false
            list.currentIndex = 0
            list.firstRow = 0
        }
        readyId = readFor
        if (shown)
            present()
    }
    onRequestChanged: read()
    onSeveralHashChanged: read()
    // Held, answered or ended: an open search keyboard goes with the sheet (the next showing starts on the rows).
    onShownChanged: if (!shown && searchEntry.shown) searchEntry.close()
    Component.onCompleted: read()
    Connections {
        target: GameData
        function onEntriesFinished(call, status, entries) {
            if (call !== picker.listCall)
                return
            if (status !== "ok") {
                picker.readStatus = status
                picker.listCall = 0
                picker.settle()
                return
            }
            const all = picker.readEntries.concat(entries)
            picker.readEntries = all
            if (entries.length === picker.pageSize) {       // a full page: there may be more
                picker.listCall = GameData.listEntries(picker.readFilter, all.length, picker.pageSize)
                return
            }
            picker.readStatus = "ok"
            picker.listCall = 0
            picker.settle()
        }
        function onSystemCountsFinished(call, status, systems) {
            if (call !== picker.systemsCall)
                return
            picker.readSystems = status === "ok" ? systems : null
            picker.systemsCall = 0
            picker.settle()
        }
    }
    Connections {
        target: Platform
        function onAccessAnswered(request, choice, result) {
            if (request !== picker.requestId || result !== "failed" || !picker.pending)
                return
            picker.failedAnswer = true
        }
    }

    // ---- answering ----
    function answer(choice, ids) {
        Platform.answerAccess(requestId, choice, ids)
    }
    function pick(id) {
        if (several) {
            toggle(id)
            return
        }
        Sfx.select()
        answer("once", [id])
    }
    function share() {
        if (chosenCount === 0) {
            Sfx.error()
            return
        }
        Sfx.select()
        answer("once", ids.filter(id => chosen[id] === true))
    }
    function cancel() {
        answer("cancel", [])
    }

    // ---- focus ----
    function focusRow() {
        list.forceLayout()
        if (list.currentItem)
            list.currentItem.forceActiveFocus()
    }
    // Where the focus lands when the picker shows (again): the first message button, else the row it was on (the first
    // of a new request), else Search when the search found nothing.
    function present() {
        if (message)
            (kind === "error" ? retryButton : cancelButton).forceActiveFocus()
        else if (shownIds.length > 0)
            focusRow()
        else
            searchRow.forceActiveFocus()
    }
    function down() {
        if (searchRow.activeFocus) {
            if (shownIds.length > 0) {
                Sfx.navigate()
                focusRow()
            }
        } else if (list.activeFocus) {
            if (list.currentIndex < shownIds.length - 1) {
                Sfx.navigate()
                list.currentIndex += 1
            } else if (several) {
                Sfx.navigate()
                shareButton.forceActiveFocus()
            }
        }
    }
    function up() {
        if (shareButton.activeFocus) {
            if (shownIds.length > 0) {
                Sfx.navigate()
                focusRow()
            }
        } else if (list.activeFocus) {
            if (list.currentIndex > 0) {
                Sfx.navigate()
                list.currentIndex -= 1
            } else if (searchShown) {
                Sfx.navigate()
                searchRow.forceActiveFocus()
            }
        }
    }
    function across(by) {
        if (kind !== "error")
            return
        const next = by < 0 ? retryButton : cancelButton
        if (!next.activeFocus) {
            Sfx.navigate()
            next.forceActiveFocus()
        }
    }

    readonly property var modalHints: {
        if (searchEntry.shown)
            return searchEntry.entryHints
        const cancelHint = { action: "back", text: qsTr("Cancel") }
        if (!several || message)
            return [{ action: "accept", text: qsTr("Select") }, cancelHint]
        const onRow = list.activeFocus && list.currentItem !== null
        const accept = !onRow ? qsTr("Select")
                     : chosen[shownIds[list.currentIndex]] === true ? qsTr("Remove") : qsTr("Choose")
        return [{ action: "accept", text: accept }, { action: "done", text: qsTr("Share %n game(s)", "", chosenCount) },
                cancelHint]
    }

    // ---- the words ----
    function titleText() {
        if (hash)
            return qsTr("%1: which copy of %2?").arg(appName).arg(gameTitle)
        if (several)
            return qsTr("%1 wants some %2 games").arg(appName).arg(systemName)
        return qsTr("%1 wants a %2 game").arg(appName).arg(systemName)
    }
    function captionText() {
        if (hash)
            return qsTr("You have more than one version it accepts. It gets the one you pick.")
        if (several)
            return qsTr("Choose the ones to share. It gets read-only copies of those games.")
        return qsTr("Pick one. %1 gets a read-only copy of its files, nothing else.").arg(appName)
    }
    // A row's line: region, discs (a set), size; an entry the identification table does not know says so first.
    function rowLine(entry) {
        const parts = []
        if (entry.identified === false)
            parts.push(qsTr("Not identified"))
        else if ((entry.region ?? "") !== "")
            parts.push(entry.region)
        if ((entry.discs ?? 1) > 1)
            parts.push(qsTr("%n disc(s)", "", entry.discs))
        if ((entry.size ?? 0) > 0)
            parts.push(Storage.formatBytes(entry.size))
        return parts.join(" · ")
    }
    function messageText() {
        if (kind === "error")
            return qsTr("Your game library can't be read.")
        if (guest)
            return qsTr("You have no %1 games yet.").arg(systemName)
        return qsTr("You have no %1 games yet. Import them from a USB drive.").arg(systemName)
    }
    function messageCaption() {
        if (kind === "error")
            return qsTr("Details: %1").arg(listStatus)
        if (guest)
            return qsTr("Guests can't import games. Switch to your profile to add some.")
        return ""
    }

    // ---- geometry (pixels): the sheet 1296 u wide (capped by the screen minus `spaceXl` each side), from the top
    // safe-area edge down to the hint bar's band (54 to 962 at 1080p); a message's sheet is as high as its content,
    // from 120 u ----
    readonly property real padding: Theme.spaceXl * u
    readonly property real sheetWidth: Math.min(1296 * u, width - 2 * Theme.spaceXl * u) // token-ok: the picker sheet's width, 04 §5.6
    readonly property real bandTop: height * Theme.safeArea
    readonly property real bandBottom: height - height * Theme.safeArea - (Theme.glyphSize + Theme.spaceM) * u
    readonly property real messageTop: Math.max(bandTop, 120 * u) // token-ok: a picker message's top, 04 §5.6
    readonly property real sheetTop: message ? messageTop : bandTop
    readonly property real sheetHeight: message ? Math.min(bandBottom - messageTop, content.implicitHeight + 2 * padding)
                                                : bandBottom - bandTop
    readonly property real rowHeight: 140 * u // token-ok: the picker's game row, 04 §5.6
    readonly property real artWidth: 192 * u // token-ok: the picker row's art, 04 §5.6
    readonly property real artHeight: 108 * u // token-ok: the picker row's art, 04 §5.6
    readonly property real headerIcon: 76 * u // token-ok: the ROM door's app icon, 04 §5.6

    visible: opacity > 0
    opacity: shown ? 1 : 0
    enabled: shown
    Behavior on opacity { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }

    Rectangle {
        anchors.fill: parent
        color: Theme.scrim
    }

    GlassSheet {
        id: sheet
        objectName: "accessPickerSheet"
        anchors.horizontalCenter: parent.horizontalCenter
        y: picker.sheetTop
        width: picker.sheetWidth
        height: picker.sheetHeight
        u: picker.u
        shown: picker.shown
    }

    Column {
        id: content
        objectName: "accessPickerContent"
        x: sheet.x + picker.padding
        y: sheet.y + picker.padding
        width: sheet.width - 2 * picker.padding
        spacing: Theme.spaceS * picker.u

        // The app that asks, the question and what it gets.
        Item {
            width: parent.width
            height: Math.max(picker.headerIcon, headerText.implicitHeight)
            AppArt {
                objectName: "accessPickerIcon"
                width: picker.headerIcon
                height: width
                radius: Theme.radiusM * picker.u
                u: picker.u
                appId: picker.appId
                appName: picker.appName
                picture: Library.itemForApp(picker.appId).art?.icon ?? ""
                monogramSize: Theme.typeHeadline
                shimmer: false
            }
            Column {
                id: headerText
                x: picker.headerIcon + Theme.spaceM * picker.u
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - x
                Text {
                    objectName: "accessPickerTitle"
                    width: parent.width
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: picker.titleText()
                    color: Theme.text
                    font.pixelSize: Theme.typeHeadline * picker.u
                    font.weight: Theme.weightDemiBold
                    Accessible.role: Accessible.StaticText
                    Accessible.name: text
                }
                Text {
                    objectName: "accessPickerCaption"
                    width: parent.width
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: picker.captionText()
                    color: Theme.text
                    font.pixelSize: Theme.typeCaption * picker.u
                }
            }
        }

        // Search: `spaceL` under the header (the column's `spaceS` plus the rest).
        Item {
            visible: picker.searchShown
            width: parent.width
            height: searchRow.height + (Theme.spaceL - Theme.spaceS) * picker.u
            SettingRow {
                id: searchRow
                objectName: "accessPickerSearch"
                anchors.bottom: parent.bottom
                kind: "page"
                width: parent.width
                u: picker.u
                label: qsTr("Search %1 games").arg(picker.systemName)
                value: picker.filter !== "" ? picker.filter : qsTr("Title")
                onActivated: searchEntry.open(qsTr("Search %1 games").arg(picker.systemName), picker.filter,
                                              { allowEmpty: true })
            }
        }

        // The search found nothing.
        Text {
            objectName: "accessPickerNoMatch"
            visible: !picker.message && picker.shownIds.length === 0
            width: parent.width
            textFormat: Text.PlainText
            text: qsTr("No match")
            color: Theme.textDim
            font.pixelSize: Theme.typeBody * picker.u
        }

        ListView {
            id: list
            objectName: "accessPickerList"
            visible: !picker.message
            Accessible.role: Accessible.List
            Accessible.name: picker.titleText()
            width: parent.width
            height: Math.max(rowStep, picker.sheetHeight - 2 * picker.padding - y
                             - (retryLine.visible ? retryLine.height + parent.spacing : 0)
                             - (footer.visible ? footer.height + parent.spacing : 0))
            readonly property real rowStep: picker.rowHeight + spacing
            // Rows wholly in view; the next one peeks.
            readonly property int fullRows: Math.max(1, Math.floor((height + spacing) / rowStep))
            // The first row in view: the list scrolls by whole rows.
            property int firstRow: 0
            readonly property int peekIndex: firstRow + fullRows < count ? firstRow + fullRows : -1
            function keepInView() {
                if (currentIndex < firstRow)
                    firstRow = currentIndex
                else if (currentIndex > firstRow + fullRows - 1)
                    firstRow = currentIndex - fullRows + 1
                contentY = originY + firstRow * rowStep
            }
            clip: true
            interactive: false
            keyNavigationEnabled: false
            spacing: Theme.spaceS * picker.u
            model: picker.shownIds
            currentIndex: 0
            onCurrentIndexChanged: {
                keepInView()
                if (currentItem && picker.shown && activeFocus)
                    currentItem.forceActiveFocus()
            }
            onHeightChanged: keepInView()

            delegate: SettingControl {
                id: row
                required property int index
                required property string modelData
                readonly property var entry: picker.byId[modelData] ?? ({})
                readonly property bool chosen: picker.several && picker.chosen[modelData] === true
                objectName: "accessPickerRow_" + modelData
                width: list.width
                height: picker.rowHeight
                cornerRadius: Theme.radiusL * picker.u
                labelVisible: false
                u: picker.u
                label: entry.title ?? ""
                accessibleValue: [picker.rowLine(entry), chosen ? qsTr("Chosen") : ""].filter(t => t !== "").join(", ")
                opacity: index === list.peekIndex && !activeFocus ? Theme.peekOpacity : 1

                AppArt {
                    objectName: "accessPickerArt"
                    x: Theme.spaceS * picker.u
                    anchors.verticalCenter: parent.verticalCenter
                    width: picker.artWidth
                    height: picker.artHeight
                    radius: Theme.radiusM * picker.u
                    u: picker.u
                    appId: row.modelData
                    appName: row.entry.title ?? ""
                    monogramSize: Theme.typeTitle
                    shimmer: false
                }
                Column {
                    x: Theme.spaceS * picker.u + picker.artWidth + Theme.spaceM * picker.u
                    anchors.verticalCenter: parent.verticalCenter
                    width: row.width - x - (Theme.spaceL + Theme.iconM + Theme.spaceS) * picker.u
                    spacing: Theme.spaceXs * picker.u
                    Text {
                        objectName: "accessPickerRowTitle"
                        width: parent.width
                        elide: Text.ElideRight
                        textFormat: Text.PlainText       // a title from the file or the identification table
                        text: row.entry.title ?? ""
                        color: Theme.text
                        font.pixelSize: Theme.typeBody * picker.u
                    }
                    Text {
                        objectName: "accessPickerRowLine"
                        width: parent.width
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        text: picker.rowLine(row.entry)
                        color: Theme.text
                        font.pixelSize: Theme.typeCaption * picker.u
                    }
                }
                Icon {
                    objectName: "accessPickerChosen"
                    visible: row.chosen
                    anchors { right: parent.right; rightMargin: Theme.spaceL * picker.u; verticalCenter: parent.verticalCenter }
                    u: picker.u
                    name: "check_circle"
                    filled: true
                }

                Keys.onReturnPressed: event => ControlState.once(event, () => picker.pick(row.modelData))
                Keys.onEnterPressed: event => ControlState.once(event, () => picker.pick(row.modelData))
            }
        }

        // The answer did not reach the service: the request is still open, the player answers again.
        Text {
            id: retryLine
            objectName: "accessPickerRetry"
            visible: picker.failedAnswer && !picker.message
            width: parent.width
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            text: qsTr("Couldn't send your answer. Try again.")
            color: Theme.errorText
            font.pixelSize: Theme.typeCaption * picker.u
        }

        // Several: how many are chosen and Share.
        Item {
            id: footer
            objectName: "accessPickerFooter"
            visible: picker.several && !picker.message
            width: parent.width
            height: Theme.rowHeight * picker.u
            Text {
                objectName: "accessPickerChosenCount"
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: qsTr("%n chosen", "", picker.chosenCount)
                color: Theme.text
                font.pixelSize: Theme.typeBody * picker.u
            }
            PrimaryButton {
                id: shareButton
                objectName: "accessPickerShare"
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                width: Math.max(300 * picker.u, implicitWidth) // token-ok: a sheet button's floor, 04 §5.6
                u: picker.u
                text: qsTr("Share %n game(s)", "", picker.chosenCount)
                dimmed: picker.chosenCount === 0
                onAccepted: picker.share()
                onBlocked: Sfx.error()
            }
        }

        // Messages: empty (Cancel only) and error (Try again, Cancel).
        Column {
            objectName: "accessPickerMessage"
            visible: picker.message
            width: parent.width
            spacing: Theme.spaceL * picker.u
            topPadding: Theme.spaceL * picker.u - parent.spacing

            Icon {
                objectName: "accessPickerGlyph"
                anchors.horizontalCenter: parent.horizontalCenter
                u: picker.u
                size: Theme.iconL
                name: picker.kind === "error" ? "warning" : picker.guest ? "info" : "usb"
            }
            Column {
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(parent.width, 1000 * picker.u) // token-ok: a picker message's text, 04 §5.6
                spacing: Theme.spaceXs * picker.u
                Text {
                    objectName: "accessPickerMessageText"
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    textFormat: Text.PlainText
                    text: picker.messageText()
                    color: Theme.text
                    font.pixelSize: Theme.typeBody * picker.u
                }
                Text {
                    objectName: "accessPickerMessageCaption"
                    visible: text !== ""
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    textFormat: Text.PlainText
                    text: picker.messageCaption()
                    color: Theme.textDim
                    font.pixelSize: Theme.typeCaption * picker.u
                }
            }
            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: Theme.spaceM * picker.u
                PrimaryButton {
                    id: retryButton
                    objectName: "accessPickerTryAgain"
                    visible: picker.kind === "error"
                    width: Math.max(300 * picker.u, implicitWidth) // token-ok: a sheet button's floor, 04 §5.6
                    u: picker.u
                    text: qsTr("Try again")
                    onAccepted: picker.retry()
                }
                SecondaryButton {
                    id: cancelButton
                    objectName: "accessPickerCancel"
                    width: Math.max(300 * picker.u, implicitWidth) // token-ok: a sheet button's floor, 04 §5.6
                    u: picker.u
                    text: qsTr("Cancel")
                    onAccepted: picker.back()
                }
            }
        }
    }

    // The keyboard of the search (full-screen, over the sheet).
    TextEntry {
        id: searchEntry
        objectName: "accessPickerSearchEntry"
        anchors.fill: parent
        u: picker.u
        onAccepted: text => picker.applyFilter(text)
    }

    function back() {
        Sfx.back()
        cancel()
    }

    // Every key but Guide stops here (Guide answers `cancel` first). Back is `cancel`, once per press; Up/Down move
    // between Search, the rows and Share; Left/Right between a message's buttons; Start shares (several).
    Keys.onPressed: event => {
        if (picker.guideKey && picker.guideKey(event.key)) {
            ControlState.once(event, picker.cancel)
            event.accepted = false          // on to the Shell: the Hub opens
            return
        }
        if (BackKey.isBackOrBackspace(event.key)) {
            ControlState.once(event, picker.back)
            return
        }
        switch (event.key) {
        case Qt.Key_Down:
            picker.down()
            break
        case Qt.Key_Up:
            picker.up()
            break
        case Qt.Key_Left:
            picker.across(-1)
            break
        case Qt.Key_Right:
            picker.across(1)
            break
        case Qt.Key_Menu:
            if (picker.several && !picker.message)
                ControlState.once(event, picker.share)
            break
        }
        event.accepted = true
    }
}
