pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit
import RuyaPlatform

// One place the games are at, pushed over the Storage tab (04 §5.18 "ROM Manager", RUY-2298): the console or a drive that is used
// for games. The frame creates it with `placeId`; its title is the place's name.
//
//   head     "Move games…" (RomMovePage; not with nothing there, dimmed while nothing can leave the place), "Stop using for games…"
//            (a drive's, connected or not: RemoveLocation, the shell asks the player) and beside them, or under them where that leaves
//            too little room, one line on the place: "214 games · 18.4 GB · 44.5 GB free" ("44.5 GB free" with nothing there), or
//            that the drive is not connected and what that means. A refusal takes the line's place, in `errorText`. A profile known
//            to be no admin has the buttons dimmed; Accept then says why there
//   grid     everything at the place (RomGameGrid, ListEntries by `location`) with the system under each title. A opens a game; a
//            file that needs a system opens the page where it gets one, on that file. All of a drive that is away say Unavailable
//
// The page opens on the first card: a file that needs a system when there is one (the door lists those first). Up from the first
// row reaches the first button, Up again the tab pill; Back from "Move games…" lands on it. With nothing there the state panel says so under the head. A game that leaves (a move, a delete) gives the focus to the one in its place. When the
// place itself goes the page asks the frame to take it away, with a game's page that is over it (`popRequested`).
RomPage {
    id: page

    required property RomSettings settings

    property string placeId
    // The games at the place, and the RemoveLocation request (the page's tests read them).
    readonly property RomEntries games: entries
    readonly property RomRequest removing: request

    readonly property var record: settings.place(placeId)
    readonly property bool away: settings.away(placeId)

    title: settings.placeName(placeId)
    condition: library.problem !== "" ? library.problem : entries.problem !== "" ? entries.problem
        : entries.loaded && entries.list.length === 0 ? "empty" : "ready"
    stateTexts: ({
        empty: { sentence: qsTr("No games here yet."), detail: "", buttonText: "", reason: "", note: "", caption: "", icon: "info" },
        failed: { sentence: qsTr("ROM Manager can't load these games."), detail: "" }
    })
    firstStop: fromMove && moveButton.visible ? moveButton : grid
    headStop: moveButton.visible ? moveButton : stopButton.visible ? stopButton : null
    // The page over this one was opened from "Move games…".
    property bool fromMove: false
    // A profile that is no admin asked for a move.
    property bool moveRefused: false
    panelTop: gridPlace.y
    headOpacity: grid.headOpacity
    focusedName: grid.focusedName
    reading: entries.call !== 0
    onRetried: entries.reload()

    readyHints: moveButton.activeFocus || stopButton.activeFocus ? [{ action: "accept", text: qsTr("Select") }]
        : entries.loaded ? [{ action: "accept", text: onFile ? qsTr("Open") : qsTr("Details") }] : []
    // The card with the focus is a file that needs a system.
    readonly property bool onFile: grid.count > 0 && grid.currentIndex >= 0 && entries.list[grid.currentIndex]?.system === ""

    function stopUsing() {
        if (request.open) {
            Sfx.error()
            return
        }
        moveRefused = false
        request.begin(RomsManage.removeLocation(placeId, {}))
    }

    function openMove() {
        fromMove = true
        pushRequested("move", { placeId: placeId })
    }

    // The place left the list (never because a read was refused: RomSettings keeps the records then).
    function checkPlace() {
        if (settings.locationsLoaded && record === null)
            popRequested()
    }

    onVisibleChanged: {
        settings?.follow(page, visible)       // the app's object may be gone first when the whole app is torn down
        if (visible)
            grid.sync()
    }

    Connections {
        target: page.settings
        function onLocationsChanged() { page.checkPlace() }
    }

    Connections {
        target: RomsManage
        function onRemoveLocationFinished(call, status, id) { request.answer(call, status, id) }
        // What there is to say of the place changed: a refusal on screen was of the state before.
        function onLocationsChanged() {
            request.problem = ""
            page.moveRefused = false
        }
    }

    RomRequest {
        id: request
        onOutcome: status => {
            if (status === "ok")
                page.popRequested()
        }
        onProblemChanged: {
            if (problem === "not-allowed")
                page.settings.notAdmin = true       // the door's only way to say the profile is no admin
            else if (problem === "not-found")
                page.popRequested()
        }
    }

    RomEntries {
        id: entries
        filter: ({ location: page.placeId })
        shown: page.visible
        onListChanged: grid.sync()
    }

    // Over the state panel too: it is the page's, not its content's.
    Item {
        id: head
        objectName: "placeHead"
        parent: page
        visible: page.condition === "ready" || page.condition === "empty"
        enabled: visible            // a hidden item would keep the focus
        width: page.width
        height: facts.under ? facts.y + facts.height : Theme.rowHeight * page.u
        opacity: page.headShown

        Flow {
            id: buttons
            width: parent.width
            spacing: Theme.spaceM * page.u

            SecondaryButton {
                id: moveButton
                objectName: "moveGames"
                visible: page.record !== null && page.record.entries + page.record.needs_system > 0
                u: page.u
                text: qsTr("Move games…")
                dimmed: page.settings.notAdmin || page.settings.stuck(page.placeId)
                onAccepted: page.openMove()
                onBlocked: {
                    Sfx.error()
                    request.problem = ""
                    page.moveRefused = page.settings.notAdmin       // else the line says already why nothing can leave
                }
                onVisibleChanged: {
                    if (!visible)
                        page.focusStopChanged()
                }
            }
            SecondaryButton {
                id: stopButton
                objectName: "stopUsing"
                visible: page.placeId !== "internal"
                u: page.u
                text: qsTr("Stop using for games…")
                dimmed: page.settings.notAdmin
                onAccepted: page.stopUsing()
                onBlocked: {
                    Sfx.error()
                    page.moveRefused = false
                    request.problem = "not-allowed"
                }
            }

            Keys.onPressed: event => {
                const to = event.key === Qt.Key_Right && moveButton.activeFocus && stopButton.visible ? stopButton
                    : event.key === Qt.Key_Left && stopButton.activeFocus && moveButton.visible ? moveButton
                    : event.key === Qt.Key_Down && page.ready && grid.count > 0 ? grid : null
                if (to === null)
                    return
                event.accepted = true
                Sfx.navigate()
                to.forceActiveFocus()
            }
        }

        TextMetrics {
            id: factWords
            font: facts.font
            text: facts.text
        }
        Text {
            id: facts
            objectName: "placeFacts"
            // Beside the buttons when two lines there hold it, else under them.
            readonly property real beside: page.headStop !== null ? buttons.childrenRect.width + Theme.spaceL * page.u : 0
            readonly property bool under: page.headStop !== null && (buttons.height > Theme.rowHeight * page.u + 1
                || factWords.advanceWidth > 1.8 * (head.width - beside))     // token-ok: a ratio: two lines, less what wrapping loses

            x: under ? 0 : beside
            y: under ? buttons.height + Theme.spaceS * page.u : 0
            width: head.width - x
            height: under ? implicitHeight : Theme.rowHeight * page.u
            verticalAlignment: Text.AlignVCenter
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            elide: Text.ElideRight
            color: request.problem !== "" || page.moveRefused ? Theme.errorText : Theme.text
            font.pixelSize: Theme.typeBody * page.u
            text: request.problem !== "" ? page.requestCaption(request, {
                    "not-allowed": qsTr("This profile can't change drives for games."),
                    "failed": qsTr("This could not be saved. Try again.")
                })
                : page.moveRefused ? page.moveDenied
                : page.record === null ? ""
                : page.away ? qsTr("Not connected. Connect it to play, move or delete these games.")
                : [page.settings.holds(page.record), page.settings.room(page.record)].filter(t => t !== "").join(" · ")
        }
    }

    Item {
        id: gridPlace
        anchors.fill: parent
        anchors.topMargin: head.height

        RomGameGrid {
            id: grid
            objectName: "placeGrid"
            u: page.u
            topPad: Theme.spaceM
            headRoom: page.headRoom + gridPlace.y
            entries: page.games
            secondLine: card => card.systemId === "" ? qsTr("Needs a system") : page.library.systemName(card.systemId)
            onTopReached: {
                if (page.headStop === null) {
                    page.leaveRequested()
                    return
                }
                Sfx.navigate()
                page.headStop.forceActiveFocus()
            }
            onOpened: card => {
                page.fromMove = false
                if (card.systemId === "")
                    page.pushRequested("needs", { openOn: card.entryId })
                else
                    page.pushRequested("game", { entryId: card.entryId, title: card.title })
            }
        }
    }
}
