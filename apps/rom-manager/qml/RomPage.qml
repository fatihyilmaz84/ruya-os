import QtQuick
import RuyaKit

// The base of every page of the ROM Manager's frame, the tab roots (Systems, Storage, Import, Settings) and the pages
// pushed over them (one system, a place, a game, a choice) alike (RUY-1569, RM-0b; the frame is RomManagerApp). A page fills the
// frame's content area and gives the frame what it needs:
//
//   title       the page's name, drawn by the frame (PageTitle) at the place every page has it
//   hints       what the buttons do on this page ({ action, text } list, 04 §5 Hint bar); the frame adds Back (a
//               pushed page) and "Tabs"; the page's own: `readyHints` while it shows its content, else what its
//               state panel's button does
//   focusFirst()  puts the focus where the page takes it when it comes to the front, and says whether it did: a
//               page with no focus stop answers false and the frame rests the focus on the tab pill (04 §5.6)
//   pushRequested(kind, properties)  asks the frame for a page over this one: kind "system", "place", "game", "needs" or "move"
//   leaveRequested()  Up from the page's first row, for a page whose content takes every Up itself (a SettingsPane):
//               the frame goes to the tab pill
//   popRequested()  the page has nothing left to show (the last game of a system went): the frame takes it away, and
//               every page over it, and lands where Back would
//   retried()   the failed state's Try again was pressed: the page reads again what it shows (the library and the jobs
//               are read by RomPage itself)
//
// The page's content is what its subclass declares inside; it shows while the page is `ready`. Otherwise one
// RomStatePanel stands in for it (every page has the three states): the first run (`empty`), the door failing
// (`failed`) and a profile that may not use the app (`not-allowed`). `condition` is the library's problem by
// default, a page that has an empty state of its own binds it. `firstStop` is the item of the content that
// takes the focus first.
//
// `jobs` (RomJobs) is the app's import jobs, `library` its game library: the frame hands both to every page. A page's own
// words for a state are its `stateTexts` (the system page's failed state says it can't load these games, the tab roots
// keep "can't reach your game library").
//
// A page with a dialog puts it on `overlay` (the frame's layer over the page, the tab bar and the title, under the hint
// bar) and sets `modal` while it is open, so the hint bar names the dialog's buttons (`readyHints`) and not the tabs. A page with its own words
// for a state (the Import tab's empty state is no first run) lists them in `stateTexts`: { <state>: { sentence,
// detail, buttonText, reason, note, caption, icon } }, each key optional ("" is a word: no button, no note); what a state
// leaves out is the frame's own.
FocusScope {
    id: page

    required property RomLibrary library
    property real u: 1

    property string title
    property var readyHints: []
    // "ready", "empty", "failed" or "not-allowed".
    property string condition: library.problem !== "" ? library.problem : "ready"
    readonly property bool ready: condition === "ready"
    property Item firstStop: null
    // A row of the page that stands over the state panel too (the Systems tab's, of the files that need a system): it takes the
    // focus first, and the panel starts `panelTop` px lower. Down from it is `focusPanel()`.
    property Item headStop: null
    property real panelTop: 0
    property Item overlay: null
    // The app's import jobs (RomJobs), given by the frame to every page like `library`.
    property RomJobs jobs: null
    property bool modal: false
    // Asked before the page is taken away by Back or another tab (RomLeaveCard); null: it goes at once.
    property RomLeaveCard guard: null
    property var stateTexts: ({})
    // How far the content's viewport may reach past the content area, set by the frame like `overlay`: sideways (the
    // safe-area margin: focus rings and art draw freely past the content) and below (the hint bar's band, where content
    // runs into the hint shade). Only a page that scrolls its content (the game page) reads them.
    property real bleedSide: 0
    property real bleedBottom: 0

    // The height (px) between the tab bar and the content area, set by the frame: the title stands in it. A page whose grid
    // needs that room says with `headOpacity` how much of the title still shows (CoverGrid, 04 §5.13 "Room").
    property real headRoom: 0
    property real headOpacity: 1
    // The same, of the page or of its state panel: what the frame gives the title.
    readonly property real headShown: ready ? headOpacity : Math.max(0, 1 - lift / (Theme.spaceL * u))
    // The page's content runs under the hint bar, so the frame's shade fades it. A page whose last line stands just over the bar
    // says no, and so does a state panel that fits or is scrolled to its end.
    property bool hintShade: true
    // Its rows may take the focus down to the hint band: the shade ends on the band (04 §2 "Hint shade").
    property bool shadeOnBand: false
    readonly property bool shadeShown: ready ? hintShade : lift < panelOver

    // The state panel is taller than its place (a large UI size), by `panelOver` px: it starts at the top, and scrolls up by
    // `lift` px while its button has the focus, the title giving way: to its end, but never further than its sentence's first
    // line just under the tab bar, so the bar cuts none of it.
    readonly property real panelOver: ready ? 0 : Math.max(0, panelTop + panel.contentHeight - height)
    readonly property real liftTo: panel.stop?.activeFocus ? Math.min(panelOver, panelTop + headRoom - Theme.spaceS * u) : 0
    property real lift: liftTo
    Behavior on lift { NumberAnimation { duration: Theme.focusMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }

    // The page is the whole screen (the game page, 04 §5.16): it has its own title and artwork, and the frame draws neither the
    // page title nor the library size. `barShown` false: the tab bar gives way too while the focus is not on it. Set by the frame
    // for such a page: how far the screen reaches above the content area (`bleedTop`), the safe area's top, where the
    // tab bar stands on the screen and whether it has the focus, and `ground`, the layer behind everything where the artwork goes.
    property bool ownScreen: false
    property bool barShown: true
    property real bleedTop: 0
    property real safeTop: 0
    property rect barRect
    property bool barFocused: false
    property Item ground: null

    // The full name of the game whose card has the focus, "" while none has: the frame shows it over the hint bar
    // (FocusedName, 04 §5.13).
    property string focusedName: ""

    readonly property var hints: {
        // A dialog's hints are all there is, whatever the page under it turned into meanwhile.
        if (modal)
            return readyHints
        switch (condition) {
        case "ready": return readyHints
        case "empty":
            if (headStop?.activeFocus)
                return readyHints
            return textOf("empty", "buttonText", buttonOf("empty")) !== "" ? [{ action: "accept", text: qsTr("Import") }] : []
        case "failed": return [{ action: "accept", text: qsTr("Try again") }]
        default: return []
        }
    }

    default property alias content: contentScope.data

    // The page's focus stop moved: the state changed, or the content's first stop came or went. The frame gives
    // the focus back to the page when it was in it and has lost its item.
    signal focusStopChanged()
    signal pushRequested(string kind, var properties)
    signal leaveRequested()
    signal popRequested()
    signal retried()

    function focusFirst() {
        const stop = ready ? firstStop : headStop ?? panel.stop
        if (!stop || !stop.visible)
            return false
        stop.forceActiveFocus()
        return true
    }

    function focusPanel() {
        if (panel.stop) {
            Sfx.navigate()
            panel.stop.forceActiveFocus()
        }
    }

    // The failed state's Try again: the door is asked again for what the pages show, the library and the jobs.
    function retry() {
        retrying = true
        stillFailing = false
        library.reload()
        if (jobs)
            jobs.refresh()
        retried()
    }

    // On screen: shown, in the app's active window (a page reads again what may have changed when this turns true).
    readonly property bool onScreen: visible && Window.active

    // Try again was pressed and not every answer is in: the button is dimmed meanwhile (a second press asks nothing),
    // and the caption of a repeated failure is gone, so the same failure answering again is seen to answer (04 §5.6).
    property bool retrying: false
    // The last Try again was answered with the failed state again: the caption says so.
    property bool stillFailing: false
    // What a page reads besides the library and the jobs (the system page's games, the game page's record): true while a
    // read is open.
    property bool reading: false
    readonly property bool inFlight: library.reloading || (jobs !== null && jobs.refreshing) || reading
    // Every answer is in: the state the answers left is settled one turn later (a page's own condition follows
    // its reader's status, which the answer writes after it closed the call).
    onInFlightChanged: {
        if (!inFlight && retrying)
            Qt.callLater(settleRetry)
    }
    function settleRetry() {
        if (inFlight)
            return
        retrying = false
        stillFailing = condition === "failed"
    }

    // What the page says in `state` for `field` of `stateTexts`, else `fallback`.
    function textOf(state, field, fallback) {
        const own = stateTexts[state]
        return own !== undefined && field in own ? own[field] : fallback
    }

    // The state panel's words (04 §5.6 "First run and errors"; the details line carries the status word as the
    // service sent it, untranslated, §6).
    function sentenceOf(state) {
        switch (state) {
        case "empty": return qsTr("No games yet. Plug in a USB drive with your game files to add them.")
        case "failed": return qsTr("ROM Manager can't reach your game library.")
        case "not-allowed": return qsTr("This profile can't use ROM Manager.")
        default: return ""
        }
    }
    function detailOf(state) {
        switch (state) {
        case "failed": return qsTr("Details: %1").arg(failure)
        case "not-allowed": return qsTr("Switch to another profile, or ask an admin to allow it.")
        default: return ""
        }
    }
    // The caption under the button: the first run's refused import, or a Try again that failed again.
    function captionOf(state) {
        if (state === "empty")
            return importCaption(library.importing)
        return state === "failed" && stillFailing ? qsTr("Still no answer. Try again in a moment.") : ""
    }
    function buttonOf(state) {
        switch (state) {
        case "empty": return qsTr("Import from USB")
        case "failed": return qsTr("Try again")
        default: return ""
        }
    }
    // The status word the failed state's details line carries: the library's, or (the library answered, the jobs did
    // not: the Import tab) the jobs'.
    readonly property string failure: library.problem !== "" || !jobs || !jobs.failed ? library.status : jobs.status
    // The caption of a refused call (04 §5.6, "the refusal caption rule"): the one table of the app's words. "" says
    // nothing; a status the page has its own words for is in `own` ({ status: sentence }, a page that knows what the
    // player tried), "busy" and "rate-limited" are one sentence each everywhere (the player can only wait: RUY-1634), and any
    // other status is "Something went wrong".
    function refusalCaption(problem, own) {
        if (problem === "")
            return ""
        if (own !== undefined && own[problem] !== undefined)
            return own[problem]
        if (problem === "busy")
            return qsTr("The game library is busy. Try again in a moment.")
        return problem === "rate-limited" ? qsTr("Wait a moment, then try again.") : wentWrong
    }
    // The caption under the first run's button and the Import tab's drive row when StartImport was refused (04 §5.6
    // "Import"): `request` is the library's `importing`.
    function importCaption(request) {
        return requestCaption(request, {
            "not-found": qsTr("The drive was unplugged."),     // as the shell's sheet said
            "rate-limited": qsTr("Wait a moment before importing again."),
            "not-allowed": qsTr("This profile can't import games.")
        })
    }
    // The same for a request the shell answers (RomRequest): "busy" from the call is another request of this app; once the door
    // has taken the call, a job that runs.
    function requestCaption(request, own) {
        return refusalCaption(request.problem, Object.assign({
            "busy": request.taken ? qsTr("The game library is busy with another job. Try again when it is done.") : undefined
        }, own))
    }
    // A profile that is no admin asked for a move.
    readonly property string moveDenied: qsTr("This profile can't move games.")
    // Why no drive was added: `request` is AddLocation's.
    function addDriveCaption(request) {
        return requestCaption(request, {
            "not-allowed": qsTr("This profile can't change drives for games."),
            "failed": qsTr("No drive was added.")       // the shell has told the player why
        })
    }
    // A name from outside, cut at 30 characters with an ellipsis as the 30th (04 §5 "Names from outside").
    function cappedName(name) {
        return name.length > 30 ? name.slice(0, 29) + "…" : name
    }
    // A member's name as the door gave it, never a path: what follows the last separator.
    function baseName(name) {
        return name.split(/[\\/]/).pop()
    }
    // What an entry's files take, and as its line: "1.3 GB", of a set "2 discs · 1.3 GB".
    function sizeOf(entry) {
        return entry.members.reduce((sum, m) => sum + m.size, 0)
    }
    function sizeText(entry) {
        const size = Format.bytes(sizeOf(entry))
        return entry.discs > 1 ? qsTr("%1 · %2", "A file's second line: its discs, then its size")
                                     .arg(qsTr("%n disc(s)", "A game card's second line: how many discs the set has", entry.discs)).arg(size)
                               : size
    }
    // What an entry that needs a system is called: its file's name, a set by its title.
    function fileName(entry) {
        return entry.discs > 1 || entry.members.length === 0 ? entry.title : baseName(entry.members[0].name)
    }
    // Why a file was not filed: the system has a game of exactly the same files (RUY-2086).
    function twinSentence(title) {
        return qsTr("You already have this game: “%1”.").arg(cappedName(title))
    }
    // The words of a refusal the player cannot act on (04 §5.6 "Game page").
    readonly property string wentWrong: qsTr("Something went wrong. Try again.")

    anchors.fill: parent

    // The state panel, in a layer that reaches from the tab bar to the screen's bottom.
    Item {
        x: -page.bleedSide
        y: -page.headRoom
        width: parent.width + 2 * page.bleedSide
        height: parent.height + page.headRoom + page.bleedBottom
        clip: page.panelOver > 0
        visible: !page.ready
        enabled: !page.ready
        Keys.onUpPressed: event => {
            event.accepted = page.headStop !== null
            if (page.headStop) {
                Sfx.navigate()
                page.headStop.forceActiveFocus()
            }
        }

        RomStatePanel {
            id: panel
            x: page.bleedSide
            y: page.headRoom + page.panelTop - page.lift
            width: page.width
            room: page.height - page.panelTop
            height: Math.max(room, contentHeight)
            u: page.u
            icon: page.textOf(page.condition, "icon", page.condition === "empty" ? "usb" : "warning")
            iconColor: page.condition === "empty" ? Theme.text : Theme.warningText
            sentence: page.textOf(page.condition, "sentence", page.sentenceOf(page.condition))
            detail: page.textOf(page.condition, "detail", page.detailOf(page.condition))
            buttonText: page.textOf(page.condition, "buttonText", page.buttonOf(page.condition))
            buttonDimmed: page.condition === "empty" ? !page.library.importAvailable : page.retrying
            reason: page.textOf(page.condition, "reason", page.condition === "empty" && buttonDimmed ? qsTr("Plug in a USB drive first.") : "")
            note: page.textOf(page.condition, "note", page.condition === "empty" ? qsTr("Artwork and game info are looked up online by game name. You can turn this off in Settings.") : "")
            caption: page.textOf(page.condition, "caption", page.captionOf(page.condition))
            onAccepted: page.condition === "empty" ? page.library.startImport() : page.retry()
            // Dimmed: no drive (the reason is the line above the button), or a Try again still on its way (no sound:
            // the press is not an error, the button says it is busy).
            onBlocked: {
                if (page.condition === "empty")
                    Sfx.error()
            }
        }
    }

    FocusScope {
        id: contentScope
        anchors.fill: parent
        visible: page.ready
        enabled: page.ready
    }

    onConditionChanged: {
        if (condition !== "failed")
            stillFailing = false
        focusStopChanged()
    }
}
