pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit
import RuyaPlatform
import "modelSync.js" as ModelSync

// The Storage tab (04 §5.18 "ROM Manager", RUY-2298): the places the games are at, and what is done with them. A column 1200 u
// wide in the kit's SettingsPane (it scrolls by whole rows), from the top:
//
//   running    the moves and the searches for games that run (RomJobs.moves, RomJobRows): A Stop… asks first
//   places     "This console", then every drive that is used for games (RomSettings.locations), also one that is not connected:
//              what it holds, and its free space, "Not connected" or "Read-only". A opens its page (`pushRequested("place")`)
//   add        "Use a drive for games…": the shell lets the player choose one (AddLocation); the app is told nothing of the drives
//              that are not used for games. A refusal is the caption under the row; a profile known to be no admin has "Admin
//              only" there, dimmed. Without any drive a note says what this is for (not to a profile that
//              can't add one)
//   ended      the last five of those jobs that ended: read-only
//
// A first read that is refused (the library, the places, the jobs) is the failed state with Try again, never an empty list; before the first
// answer there is the title alone. A refusal after that covers nothing: the places and the jobs stay as they were read last, with
// their Stop, and are read again (RomAgain).
//
// The tab opens on "This console". Back from a place's page returns to its row; when that place is gone, to the row that stands
// where it was (the next drive, else "Use a drive for games…").
// Every row is kept by what it stands for, so the focus outlives an update.
RomPage {
    id: page

    required property RomSettings settings

    // The AddLocation request (the page's tests read it).
    readonly property RomRequest adding: request

    title: qsTr("Storage")
    condition: {
        if (library.problem === "not-allowed" || settings.locationsProblem === "not-allowed")
            return "not-allowed"
        const unread = (!library.known && library.problem !== "") || (!settings.locationsLoaded && settings.locationsProblem !== "")
        return unread || jobs.failed ? "failed" : "ready"
    }
    stateTexts: ({ failed: { detail: "" } })
    reading: settings.locationsCall !== 0
    onRetried: settings.readStorage()

    readyHints: {
        if (stopDialog.shown)
            return stopDialog.modalHints
        const row = pane.focusedRow
        if (row === addRow)
            return [{ action: "accept", text: qsTr("Select") }]
        const job = row as RomJobRow
        if (job !== null)
            return running.stoppable(job.model) ? [{ action: "accept", text: qsTr("Stop…") }] : []
        return row !== null ? [{ action: "accept", text: qsTr("Open") }] : []
    }
    modal: stopDialog.shown

    // Where the page takes the focus: the row of this place, by its number in the list.
    property string lastPlace: "internal"
    property int lastIndex: 0

    function sync() {
        const at = pane.focusedRowIndex()
        ModelSync.patch(placeModel, settings.locations.map(l => ({ placeId: l.id })), (have, want) => have.placeId === want.placeId)
        pane.refocusNear(at)
        updateFirstStop()
        Qt.callLater(pane.reflow)
    }

    function updateFirstStop() {
        const at = settings.locations.findIndex(l => l.id === lastPlace)
        firstStop = places.itemAt(at >= 0 ? at : lastIndex) ?? addRow
    }

    function openPlace(id, index) {
        lastPlace = id
        lastIndex = index
        updateFirstStop()
        pushRequested("place", { placeId: id })
    }

    // The first row of the column is the frame's to leave (the pane takes every Up itself).
    function up(row, event) {
        if (pane.focusableRows()[0] === row)
            leaveRequested()
        else
            event.accepted = false
    }

    function addDrive() {
        if (settings.notAdmin || request.open)
            Sfx.error()
        else
            request.begin(RomsManage.addLocation({}))
    }

    onFirstStopChanged: focusStopChanged()
    onVisibleChanged: settings?.follow(page, visible)       // the app's object may be gone first when the whole app is torn down
    Component.onCompleted: sync()

    Connections {
        target: page.settings
        function onLocationsChanged() { page.sync() }
    }

    Connections {
        target: RomsManage
        function onAddLocationFinished(call, status, id) { request.answer(call, status, id) }
    }

    RomRequest {
        id: request
        onProblemChanged: {
            if (problem === "not-allowed")
                page.settings.notAdmin = true       // the door's only way to say the profile is no admin
            Qt.callLater(pane.reflow)
        }
    }

    SettingsPane {
        id: pane
        objectName: "storagePane"
        width: Math.min(1200 * page.u, parent.width)      // token-ok: component-local, 04 §5.18 "ROM Manager"
        height: parent.height
        u: page.u
        exitSound: false            // Back at a tab root is silent (04 §5.6): nothing is left
        onExitRequested: {}         // Back at a tab root does nothing (the frame's rule)

        RomJobRows {
            id: running
            objectName: "runningJobs"
            host: page
            column: pane
            settings: page.settings
            dialog: stopDialog
            list: page.jobs.moves.filter(j => j.state === "running")
        }

        Repeater {
            id: places
            objectName: "placeRows"
            model: ListModel { id: placeModel }

            delegate: SettingRow {
                id: placeRow

                required property string placeId
                required property int index
                readonly property var record: page.settings.place(placeId)

                objectName: "place_" + placeId
                height: 112 * page.u            // token-ok: a row with a second line, 04 §5 "Setting rows"
                cornerRadius: Theme.rowHeight * page.u / 2
                u: page.u
                kind: "page"
                label: page.settings.placeName(placeId)
                detail: record ? page.settings.holds(record) : ""
                value: record ? page.settings.room(record) : ""
                onActivated: page.openPlace(placeId, index)
                Keys.onUpPressed: event => page.up(placeRow, event)
            }
        }

        SettingRow {
            id: addRow
            objectName: "addDriveRow"
            visible: page.settings.locationsLoaded
            u: page.u
            kind: "item"
            iconName: "usb"
            label: qsTr("Use a drive for games…")
            labelWeight: Theme.weightDemiBold
            dimmed: page.settings.notAdmin
            value: page.settings.notAdmin ? qsTr("Admin only") : ""
            onActivated: page.addDrive()
        }
        RomCaption {
            objectName: "addDriveCaption"
            u: page.u
            visible: addRow.visible && request.problem !== ""
            text: page.refusalCaption(request.problem, {
                "not-allowed": qsTr("This profile can't change drives for games."),
                "failed": qsTr("No drive was added.")       // the shell has told the player why
            })
        }
        SettingNote {
            objectName: "noDriveNote"
            u: page.u
            leftPadding: Theme.spaceL * page.u
            rightPadding: Theme.spaceL * page.u
            visible: addRow.visible && page.settings.locations.length === 1 && !page.settings.notAdmin
            text: qsTr("Games can also live on a USB drive. Plug one in to use it.")
        }

        GroupLabel {
            objectName: "endedLabel"
            u: page.u
            visible: ended.list.length > 0
            text: qsTr("Moves and searches", "The last jobs that moved games, or looked for games on a drive")
        }
        RomJobRows {
            id: ended
            objectName: "endedJobs"
            host: page
            column: pane
            settings: page.settings
            dialog: stopDialog
            list: page.jobs.moves.filter(j => j.state !== "running")
        }
    }

    RomCancelDialog {
        id: stopDialog
        objectName: "stopDialog"
        parent: page.overlay ?? page
        anchors.fill: parent
        u: page.u
    }
}
