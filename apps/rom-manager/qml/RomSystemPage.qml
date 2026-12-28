pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit
import RuyaPlatform

// One system, pushed over the Systems tab (04 §5.6 "One system", §5.13, RUY-1409, RM-1): the grid of its games, Medium cover
// cards (264 x 396 u and the caption) `cardGap` apart, 6 columns from the left safe edge (x 96 at 1080p; 04 §5.2 "Left
// edge"), from y 366, whole rows, the next row peeking (RomGrid). Where a whole card does not fit under the title (a large
// UI size), the title gives way while the focus is in the grid (CoverGrid). The frame creates it with `systemId` and `title`
// (the system's name).
//
// Above the grid stands the "Default app" row (04 §5.6, RUY-1819), 900 u wide or the content's width if that is less. Its
// value is what DefaultApp says for the signed-in profile (RomAnswer): the app's name; "Choose" / "Not chosen yet" while no
// choice is stored; "None installed" (no detail line: the picker A opens says which games no app plays); "Not available"
// when the door does not say (A reads it again). A opens the shell's picker (ChooseDefaultApp, no app is named here) and
// the answer is read again after any ManageResponse to it and when the page is shown again. A refusal stands beside the
// row, which narrows to leave it 360 u, or under the row where the row would get too narrow. Beside the row, or under it where the
// row would get too narrow, stands "Move games…" (RomMovePage with this system's games, 04 §5.18): Right from the row, and Back
// lands on it. Up from the grid's first row
// reaches the row, Up from the row the tab pill; while the grid rises over the title (CoverGrid) the row fades with it.
//
// The cards are RomGameGrid's, with "2 discs" under a set's title (the page is titled with the system, so a card does not repeat
// it, and a one-disc game has no second line).
//
// The games are RomEntries: ListEntries by system, pages of 500, read again when EntriesChanged says the collection
// changed. The grid keeps its rows by entry id, so the focus stays on its card through every change; when
// the focused card goes the next one takes it, else the previous one; when the last game goes the page asks the frame
// to take it away (`popRequested`) and the frame lands on the Systems tab. A system that holds no game from the start (the
// tab lists every system, RUY-1890) is the page's empty state instead (the first run's panel with its own sentence; the
// Import button takes the focus, and the games that arrive bring the grid). Within one row of the last card the next
// page is read.
//
// A opens the game over this page (`pushRequested("game", ...)`); until the first answer (`entries.loaded`) the grid has no
// card, the hint bar has no A, and the first answer brings it; Back (the frame's) returns to the Systems tab with the
// system's tile focused. ListEntries failing is this page's failed state ("ROM Manager can't load these games.", the
// status word, Try again, which reads the library and the games again); the door refusing the profile mid-session is the
// not-allowed state.
RomPage {
    id: page

    required property RomSettings settings

    property string systemId
    // The page over this one was opened from "Move games…".
    property bool fromMove: false
    // A profile that is no admin asked for a move.
    property bool moveRefused: false
    // The games the grid shows (the page's tests read the open call).
    readonly property RomEntries games: entries

    // The default app's reader and request (the page's tests read them).
    readonly property RomAnswer defaultApp: app
    readonly property RomRequest choosing: choice
    // What the row says: "loading", "failed", "none", "choose" or "app".
    readonly property string appState: app.answer.status === "" ? "loading"
        : app.answer.status !== "ok" ? "failed"
        : !app.answer.installed ? "none"
        : app.answer.name === "" || !app.answer.chosen ? "choose"
        : "app"

    // An Accept was turned down (the error cue played).
    signal refused()

    // A has a card to open only once the first answer has come (before it the grid is empty); on the row it chooses, or reads
    // again when the answer could not be had (the bar names no A while the row is dimmed: loading).
    readyHints: defaultRow.activeFocus ? [{ action: "accept", text: appState === "failed" ? qsTr("Try again") : qsTr("Select") }]
        : moveButton.activeFocus ? [{ action: "accept", text: qsTr("Select") }]
        : entries.loaded ? [{ action: "accept", text: qsTr("Details") }] : []
    // A system that holds no game is "empty" (the tab lists every system, RUY-1890): the first run's panel with the system's own
    // sentence, its Import button and the focus on it.
    condition: library.problem !== "" ? library.problem : (entries.problem !== "" ? entries.problem : (entries.loaded && entries.list.length === 0 ? "empty" : "ready"))
    firstStop: fromMove ? moveButton : grid
    reading: entries.call !== 0
    headOpacity: ready ? grid.headOpacity : 1
    focusedName: grid.focusedName
    stateTexts: ({
        empty: {
            sentence: qsTr("No games in this system yet. Plug in a USB drive with your game files to add them.")
        },
        failed: {
            sentence: qsTr("ROM Manager can't load these games."),
            detail: qsTr("Details: %1").arg(entries.problem !== "" ? entries.status : library.status)
        }
    })

    // A page that had games and has none left asks the frame to take it away; one that opens on a system with none (the
    // tab lists them) is the empty state and stays.
    function sync() {
        const had = grid.items.count > 0
        grid.sync()
        if (had && entries.loaded && entries.list.length === 0)
            popRequested()
    }

    function chooseApp() {
        if (appState === "failed") {
            app.reload()
        } else if (appState === "loading" || choice.open) {
            Sfx.error()
            refused()
        } else {
            moveRefused = false
            choice.begin(RomsManage.chooseDefaultApp(systemId))
        }
    }

    function openMove() {
        fromMove = true
        pushRequested("move", { systemId: systemId })
    }

    function focusOn(item) {
        Sfx.navigate()
        item.forceActiveFocus()
    }

    onRetried: {
        entries.reload()
        app.reload()
    }
    // Back from a game: its page has read the entry again, so a cover that could not be had here may have come there.
    onVisibleChanged: {
        if (visible)
            grid.sync()
    }

    RomEntries {
        id: entries
        systemId: page.systemId
        shown: page.visible
        onListChanged: page.sync()
    }

    RomAnswer {
        id: app
        ask: () => RomsManage.defaultApp(page.systemId)
        shown: page.onScreen
    }

    // ChooseDefaultApp: the shell's picker; whatever it answers, the choice may be stored (cancelled and failed too).
    RomRequest {
        id: choice
        onOutcome: app.reload()
    }

    Connections {
        target: RomsManage

        function onChooseDefaultAppFinished(call, status, request) {
            choice.answer(call, status, request)
        }
    }

    // The row and its caption, fading with the title while the grid rises over them (the fade is this item's: the
    // row animates its own opacity and would trail the grid).
    Item {
        id: rowHead
        objectName: "defaultAppHead"
        // "Move games…" is beside the row, or (the row would be too narrow for its words) under it.
        readonly property real moveSpan: moveButton.width + Theme.spaceM * page.u
        readonly property bool moveUnder: width - moveSpan < wordsWidth
        readonly property real controls: moveUnder ? moveButton.y + moveButton.height : defaultRow.height
        // The row's width, and the refusal's place: beside the two, where the row leaves it `captionWidth`, or (too narrow again) under
        // them; beside the button when that has a line of its own.
        readonly property real rowWidth: Math.min(900 * page.u, moveUnder ? width : width - moveSpan)     // token-ok: component-local, 04 §5.6 "One system" (the row's width)
        readonly property real captionWidth: 360 * page.u     // token-ok: component-local, 04 §5.6 "One system" (the least a refusal gets)
        readonly property real besideWidth: Math.min(rowWidth, width - captionWidth - Theme.spaceM * page.u - moveSpan)
        // What the row's words take whole: the label (or the detail) and the value with the chevron, which takes no more
        // than half the row (04 §5).
        readonly property real wordsWidth: Math.max(2 * valueWords.advanceWidth,
            defaultRow.labelLeft + Math.max(defaultRow.labelWanted, detailWords.advanceWidth)
            + valueWords.advanceWidth + (Theme.iconM + Theme.spaceXxs + 2 * Theme.spaceS) * page.u)
        readonly property bool refused: choice.problem !== "" || page.moveRefused
        readonly property bool captionUnder: refused && !moveUnder && besideWidth < wordsWidth

        width: parent.width
        height: controls + (captionUnder ? caption.height + Theme.spaceXxs * page.u : 0)
        opacity: grid.headOpacity

        TextMetrics {
            id: valueWords
            text: defaultRow.value
            font.pixelSize: Theme.typeBody * page.u
        }
        TextMetrics {
            id: detailWords
            text: defaultRow.detail
            font.pixelSize: Theme.typeCaption * page.u
        }

        SettingRow {
            id: defaultRow
            objectName: "defaultAppRow"
            width: rowHead.refused && !rowHead.captionUnder && !rowHead.moveUnder ? rowHead.besideWidth : rowHead.rowWidth
            u: page.u
            kind: page.appState === "failed" || page.appState === "loading" ? "item" : "page"
            dimmed: page.appState === "loading"
            label: qsTr("Default app")
            value: {
                switch (page.appState) {
                case "loading": return qsTr("Loading…")
                case "failed": return qsTr("Not available")
                case "none": return qsTr("None installed")
                case "choose": return qsTr("Choose")
                }
                return app.answer.name
            }
            detail: {
                switch (page.appState) {
                case "failed": return qsTr("Default app can't be read right now.")
                case "choose": return qsTr("Not chosen yet")
                }
                return ""
            }
            onActivated: page.chooseApp()
            Keys.onRightPressed: page.focusOn(moveButton)
            Keys.onDownPressed: {
                if (rowHead.moveUnder)
                    page.focusOn(moveButton)
                else if (grid.count > 0)
                    page.focusOn(grid)
            }
        }

        SecondaryButton {
            id: moveButton
            objectName: "moveGames"
            x: rowHead.moveUnder ? 0 : defaultRow.width + Theme.spaceM * page.u
            y: rowHead.moveUnder ? defaultRow.height + Theme.spaceS * page.u : 0
            u: page.u
            text: qsTr("Move games…")
            dimmed: page.settings.notAdmin
            onAccepted: page.openMove()
            onBlocked: {
                Sfx.error()
                choice.problem = ""
                page.moveRefused = true
            }
            Keys.onLeftPressed: page.focusOn(defaultRow)
            Keys.onUpPressed: event => {
                event.accepted = rowHead.moveUnder
                if (rowHead.moveUnder)
                    page.focusOn(defaultRow)
            }
            Keys.onDownPressed: {
                if (grid.count > 0)
                    page.focusOn(grid)
            }
        }

        // A refused ChooseDefaultApp, or why "Move games…" does nothing.
        Text {
            id: caption
            objectName: "defaultAppRefusal"
            x: rowHead.captionUnder ? 0 : moveButton.x + rowHead.moveSpan
            y: rowHead.captionUnder ? rowHead.controls + Theme.spaceXxs * page.u : moveButton.y + (moveButton.height - height) / 2
            width: rowHead.width - x
            visible: rowHead.refused
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            elide: Text.ElideRight
            color: Theme.errorText
            font.pixelSize: Theme.typeCaption * page.u
            text: choice.problem !== "" ? page.refusalCaption(choice.problem) : page.moveRefused ? page.moveDenied : ""
        }
    }

    // The grid's place: under the row.
    Item {
        id: gridPlace
        anchors { left: parent.left; right: parent.right; top: rowHead.bottom; bottom: parent.bottom }

        RomGameGrid {
            id: grid
            objectName: "entriesGrid"
            u: page.u
            topPad: Theme.spaceM
            headRoom: page.headRoom + gridPlace.y
            onTopReached: page.focusOn(rowHead.moveUnder ? moveButton : defaultRow)
            entries: page.games
            secondLine: card => card.discs > 1 ? qsTr("%n disc(s)", "A game card's second line: how many discs the set has", card.discs) : ""
            onOpened: card => {
                page.fromMove = false
                page.pushRequested("game", { entryId: card.entryId, title: card.title })
            }
        }
    }
}
