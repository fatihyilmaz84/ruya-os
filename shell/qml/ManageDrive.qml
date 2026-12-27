pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// A manager app's request about the games on drives (ADR-048 A42.1, 02 §1.12, 04 §5.18; RUY-2290): `move`, `add-location` and
// `remove-location`. RomDoorHost shows it, one request at a time, only while the app that asked is in front, as the other cards
// of the ROM door. The question is GameDriveCard's, the one Settings > Storage asks; here are what an app's request adds: what is read before
// anything shows, the list to choose a drive from, and the answer. The app hears one word (and a job): never a drive's name, a
// volume, why a drive can't be used, or which app has a game open.
//
// Every number is the console's own, never the app's word. It needs the admin who asked (`allowed`), and is asked again when
// the player confirms: a profile that is no admin any more changes nothing, and the app hears "not-allowed".
//
//   move             read at once: GameData.countMove and listLocations, Platform.readHeldOpen. With one game its record, and
//                    with games open theirs (one listManagedEntries each). Nothing can go: no card, "unavailable" when what stays is on
//                    drives that are away or read-only, else "ok" without a job. Not enough room, or a game that is open:
//                    the card says so and has Cancel alone. The service looks again; when it finds one of the two after all, the same
//                    card shows it.
//   add-location     GameDrives reads the drives. One that can be used and no other: the card at once. Else the list, whose rows that can't be
//                    used say why, take the focus and do nothing. Back on the card of a drive from the list is the list again. A refusal
//                    stays on the card, for the player alone; closing it is the list again too, or with no list (and for "not-allowed")
//                    the answer ("busy", "not-allowed", else "failed" to the app).
//   remove-location  listLocations. No such location: "not-found" and no card.
//
// The numbers of a move and of a remove are what will move or be removed: they are read again with every change of the entries or
// the locations, one read at a time (a change during a read is read after it), and a confirmation waits for the read that is on
// its way (GameDriveCard's `counting`).
//
// The request closed by the service (its time is over, its app ended, the profile left): the card goes, and nothing is
// called. After the confirmation the call goes on, and an AddLocation that ends later is a toast (GameDrives.release).
//
// The host's side: request, requestId, seq, appId, pending, ready, allowed, appName, shown, present(), modalHints, as
// ManageDefaultApp's.
FocusScope {
    id: page

    property real u: 1
    property bool shown: false
    property string appName: ""
    property var titleOf: null           // (app id) -> its name, of the app that has a game open

    // ---- the host's side ----
    property var request: ({})
    readonly property string requestId: request.request ?? ""
    readonly property real seq: request.seq ?? 0
    readonly property string appId: request.app ?? ""
    readonly property bool pending: requestId !== ""
    readonly property bool ready: pending && openFor === requestId && read
    readonly property bool allowed: {
        // mayManage() has no notify signal: read what it depends on.
        const seat = Profiles.activeProfile + "/" + (Profiles.active.role ?? "")
        return pending && seat !== "/" && Platform.mayManage(request.profile)
    }
    readonly property var modalHints: choosing ? (rows.length === 0 || usable(rows[list.currentIndex]) ? [{ action: "accept", text: qsTr("Select") }] : [])
                                                 .concat([{ action: "back", text: qsTr("Cancel") }])
                                               : card.modalHints

    // ---- per request ----
    property string openFor: ""          // the request that is read or shown ("" while none)
    property var asked: ({})             // that request, as it came
    property bool read: false            // the card or the list has what it shows
    property bool choosing: false        // the list of drives is up
    property bool fromList: false        // the card's drive was chosen from the list
    property bool following: false

    // Once per request (the same request comes again as a new map whenever Platform's list changes).
    function take() {
        const next = page.request
        const id = next.request ?? ""
        if (openFor === id)
            return
        openFor = ""                     // what closes now is nobody's answer
        card.close()
        reset()
        openFor = id
        asked = next
        if (id === "")
            return
        switch (next.action) {
        case "move":
        case "remove-location":
            readNumbers("")
            break
        case "add-location":
            following = true
            GameDrives.follow()
            chooseWhenRead()
            break
        }
    }
    function reset() {
        asked = ({})
        read = false
        choosing = false
        fromList = false
        changedMeanwhile = false
        locationsCall = 0
        countCall = 0
        entriesCall = 0
        openCall = 0
        waitsForHeld = false
        if (following) {
            following = false
            GameDrives.unfollow()
        }
    }
    onRequestChanged: take()
    Component.onCompleted: take()
    Component.onDestruction: if (following) GameDrives.unfollow()

    // The one answer. The host hides the card with it.
    function answer(status, job) {
        const id = openFor
        openFor = ""
        card.close()
        reset()
        openFor = id                     // before the answer: Platform lists the request once more with it, and that one is not a new one
        Platform.answerDrive(id, status, job)
    }

    function present() {
        if (choosing)
            focusList()
        else
            card.present()
    }

    // ---- what is read ----
    property real locationsCall: 0
    property real countCall: 0
    property real entriesCall: 0         // the record of the one game that goes
    property real openCall: 0            // the records of the open games
    property bool waitsForHeld: false
    property var locations: []
    property string countStatus: ""
    property var count: ({})
    property var held: []
    property string stopped: ""          // what the service refused a move for that was asked with other numbers
    property var game: null
    property var openGames: []

    readonly property bool reading: locationsCall !== 0 || countCall !== 0 || waitsForHeld || entriesCall !== 0 || openCall !== 0
    property bool changedMeanwhile: false    // what is being read is not the newest any more

    function readNumbers(because) {
        changedMeanwhile = false
        if (asked.action === "move")
            readMove(because)
        else
            locationsCall = GameData.listLocations()
    }
    // The entries or the locations are others.
    function numbersChanged() {
        if ((asked.action !== "move" && asked.action !== "remove-location") || card.asked !== 0)
            return                       // `card.asked`: it is confirmed, and the service's answer counts
        if (reading)
            changedMeanwhile = true
        else
            readNumbers("")
    }
    // What was read is old already, and is read again.
    function readAgain() {
        if (!changedMeanwhile)
            return false
        readNumbers(stopped)
        return true
    }

    function readMove(because) {
        stopped = because
        game = null
        openGames = []
        entriesCall = 0
        openCall = 0
        locationsCall = GameData.listLocations()
        countCall = GameData.countMove(asked.args.filter, asked.args.location)
        waitsForHeld = true
        Platform.readHeldOpen()
    }
    // The three answers are in: what is still missing for the words, or no card at all.
    function countedMove() {
        if (locationsCall !== 0 || countCall !== 0 || waitsForHeld || readAgain())
            return
        if (countStatus !== "ok") {
            answer(["invalid-argument", "not-found", "unavailable", "read-only"].includes(countStatus) ? countStatus : "failed", "")
            return
        }
        if (count.entries === 0) {
            answer(count.away + count.readonly > 0 ? "unavailable" : "ok", "")
            return
        }
        if (!record(asked.args.location)) {
            answer("failed", "")
            return
        }
        const filter = asked.args.filter
        if (count.entries === 1)
            entriesCall = GameData.listManagedEntries(Object.assign({}, filter, { location: count.from }), 0, 500)
        const ids = Array.from(new Set([].concat(...held.map(h => h.ids)))).filter(id => !filter.ids || filter.ids.includes(id))
        if (ids.length > 0)
            openCall = GameData.listManagedEntries(Object.assign({}, filter, { ids: ids.slice(0, 500) }), 0, 500)
        showMove()
    }
    function record(location) {
        return locations.find(l => l.id === location)
    }
    function showMove() {
        if (reading || readAgain())
            return
        const to = record(asked.args.location)
        const by = GameDrives.whoHas(held, openGames, asked.profile)
        const nameOf = place => (place?.name ?? "") === "" ? "" : GameDriveText.nameAmong(place, locations)
        const numbers = {
            state: openGames.length > 0 || stopped === "in-use" ? "open" : count.need > to.free || stopped === "no-space" ? "room" : "ask",
            count: count.entries, bytes: count.bytes, need: count.need, away: count.away, readonly: count.readonly,
            to: to.id, toName: nameOf(to), toLong: (to.name ?? "").length > 30, free: to.free, from: count.from, fromName: nameOf(record(count.from)),
            title: game?.title ?? "", discs: game?.discs ?? 1,
            open: { count: openGames.length, title: openGames[0]?.title ?? "", elsewhere: by.elsewhere,
                    app: by.app !== "" && titleOf ? titleOf(by.app) : by.app }
        }
        if (card.opened)
            card.again(numbers)
        else
            openCard(() => card.openMove(asked.args.filter, numbers))
        read = true
    }
    // Opens the card. The focus goes back through the host's `released`.
    function openCard(how) {
        how()
        card.returnTo = null
        choosing = false
    }

    Connections {
        target: GameData
        function onLocationsFinished(call, status, list) {
            if (call !== page.locationsCall)
                return
            page.locationsCall = 0
            if (page.asked.action !== "move" && page.readAgain())
                return
            page.locations = status === "ok" ? list : []
            if (page.asked.action === "move") {
                page.countedMove()
                return
            }
            const place = page.record(page.asked.args.location)
            if (!place) {
                page.answer(status === "ok" ? "not-found" : "failed", "")
                return
            }
            const games = GameDriveText.gamesOn(place)
            if (card.opened)
                card.recount(games)
            else
                page.openCard(() => card.openRemove(place.id, place.name, games))
            page.read = true
        }
        function onCountMoveFinished(call, status, count) {
            if (call !== page.countCall)
                return
            page.countCall = 0
            page.countStatus = status
            page.count = count
            page.countedMove()
        }
        function onEntriesFinished(call, status, entries) {
            if (call === page.entriesCall) {
                page.entriesCall = 0
                page.game = entries.find(e => e.available) ?? null
                page.showMove()
            } else if (call === page.openCall) {
                page.openCall = 0
                page.openGames = entries.filter(e => e.location !== page.asked.args.location)
                page.showMove()
            }
        }
        function onLocationsChanged() { page.numbersChanged() }
        function onEntriesChanged() { page.numbersChanged() }
    }
    Connections {
        target: Platform
        function onHeldOpenListed(status, held) {
            if (!page.waitsForHeld)
                return
            page.waitsForHeld = false
            page.held = held             // none when it is not known: Move looks itself
            page.countedMove()
        }
    }

    // ---- the drives an app's add-location can choose from ----
    property string focusedVolume: ""    // the row the focus is on: the rows are new ones with every change of the drives
    readonly property var rows: Storage.volumes.filter(v => v.removable && (v.mounted || v.filesystem === "unknown")).map(v => {
        const state = v.filesystem === "unknown" ? "unsupported" : GameDrives.locationOn(v.id) !== "" ? "added" : GameDrives.stateOf(v.id)
        return { volume: v.id, label: v.label, state: state,
                 detail: state === "free" || state === "" ? [Storage.filesystemName(v.filesystem), GameDriveText.room(v.freeBytes, v.sizeBytes)].join(" · ")
                                                          : GameDriveText.cannotChoose(state) }
    })
    function usable(row) {
        return row !== undefined && row.state === "free"
    }
    function chooseWhenRead() {
        if (asked.action !== "add-location" || read || GameDrives.reading)
            return
        if (rows.length === 1 && usable(rows[0])) {
            use(rows[0])
        } else {
            choosing = true
            focusedVolume = ""
        }
        read = true
    }
    function use(row) {
        openCard(() => card.openAdd(row.volume, row.label))
    }
    Connections {
        target: GameDrives
        function onChanged() { page.chooseWhenRead() }
    }
    function accept(row) {
        if (!usable(row))
            return
        Sfx.select()
        fromList = true
        use(row)
    }
    function cancel() {
        Sfx.back()
        answer("cancelled", "")
    }
    function focusList() {
        if (rows.length === 0) {
            noneButton.forceActiveFocus()
            return
        }
        const was = rows.findIndex(r => r.volume === focusedVolume)
        list.currentIndex = Math.max(0, was >= 0 ? was : rows.findIndex(r => usable(r)))
        focusedVolume = rows[list.currentIndex].volume
        list.forceLayout()
        if (list.currentItem)
            list.currentItem.forceActiveFocus()
    }
    function step(by) {
        const next = list.currentIndex + by
        if (next < 0 || next >= list.count)
            return
        Sfx.navigate()
        list.currentIndex = next
        focusedVolume = rows[next].volume
    }
    // A drive came or went under the list: the focus stays where there is something.
    onRowsChanged: if (choosing && shown) Qt.callLater(refocus)
    function refocus() {
        if (choosing && shown && activeFocus)
            focusList()
    }

    // The host counts a card by its opacity: 1 until what was up has faded out.
    opacity: card.opacity > 0 || sheet.opacity > 0 ? 1 : 0

    readonly property real padding: Theme.spaceXl * u
    readonly property real rowHeight: 112 * u        // token-ok: component-local, 04 §5.18

    FocusScope {
        id: sheet
        objectName: "driveSheet"
        anchors.fill: parent
        visible: opacity > 0
        opacity: page.shown && page.choosing ? 1 : 0
        enabled: page.shown && page.choosing
        Behavior on opacity { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }

        Rectangle {
            anchors.fill: parent
            color: Theme.scrim
        }
        GlassSheet {
            id: glass
            objectName: "driveSheetGlass"
            anchors.horizontalCenter: parent.horizontalCenter
            y: Theme.bandTop(page.height)
            width: Math.min(1296 * page.u, page.width - 2 * Theme.spaceXl * page.u) // token-ok: component-local, 04 §5.18
            height: Math.min(Theme.bandBottom(page.height, page.u) - y, content.implicitHeight + 2 * page.padding)
            u: page.u
            shown: page.shown && page.choosing
        }
        Column {
            id: content
            x: glass.x + page.padding
            y: glass.y + page.padding
            width: glass.width - 2 * page.padding
            spacing: Theme.spaceL * page.u

            Item {
                id: header
                width: parent.width
                height: Math.max(headerIcon.visible ? headerIcon.height : 0, words.height)
                Icon {
                    id: headerIcon
                    // At the largest size the words need the width.
                    visible: Theme.uiScale < 2
                    anchors.verticalCenter: parent.verticalCenter
                    u: page.u
                    size: Theme.iconL
                    name: "usb"
                }
                Column {
                    id: words
                    x: headerIcon.visible ? headerIcon.width + Theme.spaceM * page.u : 0
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - x
                    Text {
                        objectName: "driveSheetTitle"
                        width: parent.width
                        wrapMode: Text.Wrap
                        text: qsTr("Choose a drive for games")
                        color: Theme.text
                        font.pixelSize: Theme.typeHeadline * page.u
                        font.weight: Theme.weightDemiBold
                        Accessible.role: Accessible.StaticText
                        Accessible.name: text
                    }
                    Text {
                        objectName: "driveSheetAsker"
                        width: parent.width
                        elide: Text.ElideRight
                        textFormat: Text.PlainText      // an app's name
                        text: qsTr("Asked by %1.").arg(page.appName)
                        color: Theme.textDim
                        font.pixelSize: Theme.typeCaption * page.u
                    }
                }
            }

            WholeRowsList {
                id: list
                objectName: "driveSheetList"
                visible: page.rows.length > 0
                width: parent.width
                Accessible.role: Accessible.List
                Accessible.name: qsTr("Choose a drive for games")
                rowHeight: page.rowHeight
                spacing: Theme.spaceS * page.u
                peek: Theme.spaceXl * page.u
                room: Theme.bandBottom(page.height, page.u) - glass.y - 2 * page.padding - header.height - content.spacing
                shown: page.shown && page.choosing
                model: page.rows
                delegate: SettingRow {
                    id: row
                    required property var modelData
                    required property int index
                    objectName: "driveSheetRow_" + modelData.volume
                    kind: dimmed ? "item" : "page"          // no chevron: a drive that can't be used opens nothing
                    width: list.width
                    height: page.rowHeight
                    u: page.u
                    iconName: "usb"
                    label: GameDriveText.driveName(modelData.label)
                    detail: modelData.detail
                    dimmed: !page.usable(modelData)
                    detailExplains: dimmed
                    opacity: index === list.peekIndex && !activeFocus ? Theme.peekOpacity : 1
                    onActivated: page.accept(modelData)
                }
            }

            Column {
                objectName: "driveSheetNone"
                visible: page.rows.length === 0
                width: parent.width
                spacing: Theme.spaceL * page.u
                Text {
                    objectName: "driveSheetNoneText"
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    text: qsTr("No drive to use. Connect a USB drive.")
                    color: Theme.text
                    font.pixelSize: Theme.typeBody * page.u
                }
                DialogButton {
                    id: noneButton
                    objectName: "driveSheetCancel"
                    anchors.horizontalCenter: parent.horizontalCenter
                    u: page.u
                    fixedWidth: true
                    text: qsTr("Cancel")
                    onActivated: page.cancel()
                }
            }
        }

        // Every key stops here.
        Keys.onPressed: event => {
            if (BackKey.isBackOrBackspace(event.key))
                ControlState.once(event, page.cancel)
            else if (event.key === Qt.Key_Down)
                page.step(1)
            else if (event.key === Qt.Key_Up)
                page.step(-1)
            event.accepted = true
        }
    }

    GameDriveCard {
        id: card
        objectName: "manageDriveCard"
        anchors.fill: parent
        u: page.u
        appName: page.appName
        held: !page.shown
        // Why a drive can't be used is the player's to know alone; the app words the rest.
        refusesHere: action === "add"
        counting: page.reading
        mayAct: () => {
            if (Platform.mayManage(page.asked.profile))
                return true
            page.answer("not-allowed", "")
            return false
        }
        onMoveStopped: status => page.readNumbers(status)
        onClosed: {
            if (page.openFor === "")
                return
            const word = card.outcome.status
            // Another drive may do; a profile that may not is refused with every one.
            if (page.fromList && word !== "ok" && word !== "not-allowed") {
                page.fromList = false
                page.choosing = true
                page.focusList()
                return
            }
            const known = ["ok", "cancelled", "not-allowed", "busy"]
            const more = { "move": ["invalid-argument", "not-found", "unavailable", "read-only"], "remove": ["not-found"] }
            page.answer(known.concat(more[card.action] ?? []).includes(word) ? word : "failed", card.outcome.job)
        }
    }
}
