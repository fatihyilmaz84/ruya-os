pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit
import RuyaPlatform

// Choose where: the sheet that asks where games go, and asks the shell to move them there (04 §5.18 "Choose where", RUY-2334;
// board docs/design/rom-drives/Rm-target). The page that chooses games (RomMovePage) and a game's page ("Stored on") open it.
//
//   what       what moves: { filter (Move's own), count, name (of the one game, "" for more), system (the name of the one they are
//              all of, "" when that is not said), bytes, from (the one place they are
//              all at, "" for several, or when that is not known) }. The page keeps it up to date, also under the open sheet
//   needFor    how many bytes at least have to go to the place `id`: what is there already needs no room
//
//   places     every place but `from`, with its free space. One that can't take the games is dimmed and says why; it takes the
//              focus and A does nothing. The focus starts on the first that can
//   Another drive…   AddLocation: the shell lets the player choose one. The sheet stays, and the new place has the focus when it is
//              in the list
//
// While a drive is being searched for games the library takes no other job: no row can be used, all are dimmed, and the line says
// which drive it is and that a move has to wait. The focus is where it would be otherwise.
//
// A on a place is Move; the shell's card asks the player and says for itself what does not fit or is open. Then: "ok" with a job
// closes the sheet, and `running` is true while that job runs; "ok" without one closes it too (`nothingMoved`); "cancelled" leaves
// the sheet as it was; a refusal is the line under the list. A profile that turns out to be no admin has the sheet closed
// (`settings.notAdmin`). A second move that is cancelled, refused or has nothing to do leaves the first one running.
//
//   news       what the page has to say of it, { text, color, parts } or null: why the last request did nothing (once the sheet is
//              closed), else that nothing had to be moved and that a move runs, both when both hold (`parts`, the older news
//              last: a line with little room drops the first). The first two go with forget()
RomSheet {
    id: sheet

    required property RomPage host
    required property RomSettings settings
    property var what: ({ filter: {}, count: 0, name: "", system: "", bytes: 0, from: "" })
    property var needFor: id => 0
    // What the open sheet asks about: it keeps its words while it fades out, when the page has already forgotten its choice.
    property var subject: ({ filter: {}, count: 0, name: "", system: "", bytes: 0, from: "" })
    // The two requests (the tests read them).
    readonly property alias moving: move
    readonly property alias adding: add

    // The job of the last move that started, how many games it moves, and whether it still runs.
    property string job: ""
    property int jobCount: 0
    readonly property bool running: job !== "" && host.jobs?.find(job)?.state === "running"
    property int asked: 0           // how many games the open request is for
    readonly property string runningText: jobCount === 1 ? qsTr("The game is being moved. The Storage tab shows how far it is.")
                                                           : qsTr("The games are being moved. The Storage tab shows how far it is.")

    // The last move was asked for and had nothing to do.
    property bool nothingMoved: false
    // Why the last request did nothing.
    readonly property string refusal: move.problem !== "" ? host.requestCaption(move, moveWords) : host.addDriveCaption(add)

    readonly property var news: {
        if (!shown && refusal !== "")
            return { text: refusal, color: Theme.errorText, parts: [refusal] }
        const parts = []
        if (nothingMoved)
            parts.push(qsTr("Nothing had to be moved."))
        if (running)
            parts.push(runningText)
        return parts.length > 0 ? { text: parts.join(" "), color: Theme.text, parts: parts } : null
    }

    readonly property var modalHints: (usable(list.currentIndex) ? [{ action: "accept", text: qsTr("Select") }] : [])
        .concat([{ action: "back", text: qsTr("Cancel") }])

    // The games are on their way.
    signal started()

    readonly property var moveWords: ({
        "not-allowed": host.moveDenied,
        "not-found": qsTr("That drive is no longer used for games."),
        "unavailable": qsTr("These games can't be moved now. Check that the drives are connected and not locked."),
        "read-only": qsTr("The drive is read-only."),
        "failed": qsTr("The move could not start. Try again.")
    })

    // A drive that is being searched for games: until that is done the library moves nothing and adds no drive.
    readonly property var search: host.jobs?.moves.find(j => j.kind === "rom-check" && j.state === "running") ?? null

    prefix: "move"
    readonly property bool named: subject.count === 1 && subject.name !== ""
    titlePattern: named ? qsTr("Move “%1”", "%1 is a game")
        : subject.system !== "" ? qsTr("Move %Ln %1 game(s)", "%1 is a system", subject.count) : ""
    titleName: named ? host.cappedName(subject.name) : subject.system
    title: titlePattern !== "" ? titleWith(titleName) : qsTr("Move %Ln game(s)", "", subject.count)
    file: {
        const size = Format.bytes(subject.bytes)
        const drive = settings.place(subject.from)?.name ?? ""
        return subject.from === "" ? size
            : subject.from === "internal" ? qsTr("%1, now on this console", "%1 is how large the games are").arg(size)
            : drive === "" ? qsTr("%1, now on a USB drive", "%1 is how large the games are").arg(size)
            : qsTr("%1, now on %2", "%1 is how large the games are, %2 a drive").arg(size).arg(drive)
    }
    working: move.open || add.open
    caption: refusal !== "" ? refusal
        : search !== null ? qsTr("%1 is being searched for games. Move them when that is done.", "%1 is a drive").arg(host.cappedName(settings.nameOf(search.location, search.title)))
        : ""
    captionColor: refusal !== "" ? Theme.errorText : Theme.text

    wanted: ids.length <= 4 ? ids.length * list.rowStep - list.spacing - lastShorter : 4 * list.rowStep - list.spacing + list.peek
    listHeight: list.height - (list.scrolls ? 0 : lastShorter)
    // Another drive… is one line, not two.
    readonly property real lastShorter: (112 - Theme.rowHeight) * u     // token-ok: a row with a second line, 04 §5 "Setting rows"

    // The rows by id: the places in the settings' order, "" for Another drive….
    property var ids: [""]
    // While a drive is being added: the places that were there before.
    property var before: null

    // Opens it on the first place that can take the games; the focus goes back to `from`.
    function open(from) {
        forget()
        subject = what
        ids = wantedIds()
        show(from)
        Sfx.open()
        const first = ids.findIndex(id => reasonFor(id) === "")
        focusRow(first)
    }

    // What the last request came to is not said any more.
    function forget() {
        forgetRefusal()
        nothingMoved = false
    }
    function forgetRefusal() {
        move.problem = ""
        add.problem = ""
    }

    function wantedIds() {
        return settings.locations.filter(l => l.id !== subject.from).map(l => l.id).concat([""])
    }

    function reasonFor(id) {
        const place = settings.place(id)
        return id === "" || place === null ? "" : settings.cannotTake(place, needFor(id))
    }

    // A does something on the row.
    function usable(index) {
        return search === null && index >= 0 && index < ids.length && reasonFor(ids[index]) === ""
    }

    // The places changed: the focus stays on its place, goes to the one that was just added, else to the row that stands there now.
    function sync() {
        const next = wantedIds()
        if (!shown || next.join() === ids.join())
            return
        const id = ids[list.currentIndex]
        const at = list.currentIndex
        const added = before === null ? -1 : next.findIndex(i => i !== "" && !before.includes(i))
        const same = next.indexOf(id)
        const had = list.activeFocus
        ids = next
        if (added >= 0)
            before = null
        const to = added >= 0 ? added : same >= 0 ? same : Math.min(at, next.length - 1)
        if (had)
            focusRow(to)
        else
            list.currentIndex = to
    }

    function focusRow(index) {
        list.currentIndex = index
        list.forceLayout()
        list.currentItem?.forceActiveFocus()
    }

    function choose(id) {
        if (working || !usable(ids.indexOf(id))) {
            Sfx.error()
            return
        }
        forget()
        if (id === "") {
            before = settings.locations.map(l => l.id)
            add.begin(RomsManage.addLocation({}))
        } else {
            asked = subject.count
            move.begin(RomsManage.move(subject.filter, id, {}))
        }
    }

    onWhatChanged: {
        if (!shown || what.count === 0)
            return
        subject = what
        sync()
    }

    Connections {
        target: sheet.settings
        function onLocationsChanged() { sheet.sync() }
        function onNotAdminChanged() {
            if (sheet.settings.notAdmin && sheet.shown)
                sheet.hide()
        }
    }

    Connections {
        target: RomsManage
        function onMoveFinished(call, status, id) { move.answer(call, status, id) }
        function onAddLocationFinished(call, status, id) { add.answer(call, status, id) }
    }

    RomRequest {
        id: move
        onOutcome: (status, job) => {
            if (status !== "ok")
                return
            sheet.hide()
            if (job === "") {
                sheet.nothingMoved = true
                return
            }
            sheet.job = job
            sheet.jobCount = sheet.asked
            sheet.started()
        }
        onProblemChanged: {
            if (problem === "not-allowed")
                sheet.settings.notAdmin = true      // the door's only way to say the profile is no admin
        }
    }

    RomRequest {
        id: add
        onOutcome: status => {
            if (status !== "ok")
                sheet.before = null
        }
        onProblemChanged: {
            if (problem !== "")
                sheet.before = null
            if (problem === "not-allowed")
                sheet.settings.notAdmin = true
        }
    }

    WholeRowsList {
        id: list
        objectName: "movePlaces"
        Accessible.role: Accessible.List
        Accessible.name: sheet.title
        focus: true
        width: parent.width
        rowHeight: 112 * sheet.u        // token-ok: a row with a second line, 04 §5 "Setting rows"
        spacing: Theme.spaceS * sheet.u
        peek: 48 * sheet.u              // token-ok: component-local, 04 §5.6 (the ROM Manager's list peek)
        room: sheet.room + (count <= 4 ? sheet.lastShorter : 0)
        wantedRows: Math.min(count, 4)
        shown: sheet.shown
        model: sheet.ids.length

        // Every cell is as high as the others (the list scrolls by whole rows); the last one's row is lower.
        delegate: FocusScope {
            id: cell

            required property int index
            readonly property string placeId: sheet.ids[index] ?? ""
            readonly property bool another: placeId === ""
            readonly property string reason: sheet.reasonFor(placeId)
            readonly property var place: sheet.settings.place(placeId)

            width: ListView.view.width
            height: list.rowHeight
            opacity: index === list.peekIndex && !activeFocus ? Theme.peekOpacity : 1
            onActiveFocusChanged: {
                if (activeFocus)
                    list.currentIndex = index
            }

            SettingRow {
                objectName: cell.another ? "moveAnother" : "moveTo_" + cell.placeId
                focus: true
                width: parent.width
                height: cell.another ? Theme.rowHeight * sheet.u : parent.height
                cornerRadius: Theme.rowHeight * sheet.u / 2
                u: sheet.u
                kind: cell.another || !sheet.usable(cell.index) ? "item" : "page"
                iconName: cell.another ? "usb" : ""
                label: cell.another ? qsTr("Another drive…") : sheet.settings.placeName(cell.placeId)
                labelWeight: cell.another ? Theme.weightDemiBold : Font.Normal
                detail: cell.reason !== "" ? cell.reason : cell.place ? sheet.settings.room(cell.place) : ""
                dimmed: !sheet.usable(cell.index)
                detailExplains: cell.reason !== ""
                onActivated: sheet.choose(cell.placeId)
            }
        }

        onActiveFocusChanged: {
            if (activeFocus && currentItem && !currentItem.activeFocus)
                currentItem.forceActiveFocus()
        }
    }

    Keys.onPressed: event => {
        const step = event.key === Qt.Key_Down ? 1 : event.key === Qt.Key_Up ? -1 : 0
        const to = list.currentIndex + step
        if (BackKey.isBackOrBackspace(event.key)) {
            ControlState.once(event, () => {
                Sfx.back()
                sheet.hide()
            })
        } else if (step !== 0 && to >= 0 && to < list.count) {
            Sfx.navigate()
            sheet.focusRow(to)
        }
        event.accepted = true
    }
}
