import QtQuick
import RuyaShell

// Base for every full-screen section opened from the home shelf: a title below the header,
// a content area inside the safe area, and Back handling. Content goes in as children and
// should contain one `focus: true` element, which receives focus when the page opens.
FocusScope {
    id: page

    property real u: 1
    // The page's rows may take the focus down to the hint band: the hint shade then ends on the band instead of
    // fading out above it (04 §2 "Hint shade"). false: pictures run under it.
    property bool shadeOnBand: false
    property string title
    // The name of something from outside that `title` starts with (`name · page`, "" for none): the name may take half of
    // the title's width, more where the words after it need less, and is cut at its own end past that; the words get the
    // rest and are cut at theirs (04 §5.20).
    property string titleSubject: ""
    property string version      // image version, set by the shell
    property Item overlay        // full-screen layer above pages, for modals (PIN pad, keyboard)
    property var params: ({})    // plain object given to Shell.openPage(key, params)

    // Safe-area insets, set by the shell.
    property real marginX: 0
    property real marginY: 0

    // The foot of the top bar, set by the shell, and the height (px) between it and the content: the title stands in it. A page
    // whose cards need that room (04 §5.13 "Room") says with `headOpacity` how much of the title still shows.
    property real topBarFoot: 0
    readonly property real headRoom: Math.max(0, contentArea.y - topBarFoot)
    property real headOpacity: 1
    // What stands before the title, `spaceM` from it and centred on its line (the person of Edit profile, 04 §5.19); null
    // for none.
    property Component titleLead: null
    readonly property real leadRoom: titleLeadSlot.item ? titleLeadSlot.width + Theme.spaceM * u : 0
    // The full name of the focused cover card, for the line over the hint bar (04 §5.13): CoverGrid's `focusedName`.
    property string focusedName: ""
    property string focusedLead: ""         // what stands before it, and the end of that which is never cut (FocusedName)
    property string focusedLeadTail: ""
    // The whole top bar lies over the page (04 §5.16): the section nav and the bell too, which a page that is not a section has
    // not. The section it was opened from stays marked; Up from the page's first row (`upFromTop`) and LB/RB lead there.
    property bool wholeBar: false
    // A page that is the whole screen (04 §5.16): no title, and its content starts at the screen's top edge, under the top bar.
    // `title` is still its name. Its `artwork` goes into `ground` (set by the shell), a layer in L0 that comes and goes with
    // the page but does not slide, so glass blurs it as any other background; the shell stops the console's own background
    // while the artwork covers it. `moving` (set by the shell): the page fades or slides now.
    property bool ownScreen: false
    property Item ground: null
    property PageArtwork artwork: null
    property bool moving: false
    // The header with the cover that a card's cover moves to (04 §5.16 "Way in", CoverMove); null for a page without.
    property GameHeader coverHeader: null
    // Another page lies over this one, or something over the pages has the focus for a moment: a menu, a dialog, the Hub, an
    // app (set by the shell). The cards of the page stay as they are then.
    property bool covered: false

    // A page that shows one controller (its page, its Button test, its Controls in games pages) draws
    // that pad's glyphs in the hint bar, after that pad's Confirm choice, whatever pad pressed last
    // (RUY-41, 04 §3.7): set its family and mode here. "" = the active input's.
    property string glyphFamily: ""
    property string glyphConfirmMode: ""
    // What the buttons do on this page, for the shell's hint bar (T-158): a list of { action, text }.
    // Override it for a page with nothing to select: `hints: page.backOnlyHints`; `selectHints` is the default, for a
    // page that switches between the two.
    readonly property var backOnlyHints: [{ action: "back", text: qsTr("Back") }]
    readonly property var selectHints: [
        { action: "accept", text: qsTr("Select") },
        { action: "back", text: qsTr("Back") }
    ]
    property var hints: selectHints

    default property alias content: contentArea.data

    // A page with a fixed column at the left of its pane (04 §5.20): the column, `columnWidth` u wide, is kept while
    // the pane beside it gets `pane.minWidth`; else it is not drawn and the pane has the whole content width.
    function besideColumn(columnWidth) {
        return (columnWidth + Theme.spaceXxl) * u
    }
    function keepsColumn(columnWidth, pane) {
        return width - 2 * marginX - besideColumn(columnWidth) >= pane.minWidth - 0.5
    }
    // The height between the title and the hint bar.
    readonly property real contentHeight: contentArea.height
    // The title is wider than the page: it is drawn cut.
    readonly property bool titleCut: titleFit.elidedText !== title

    // The Options menu (02 §1.7). A page with items that have one asks the Shell to open it:
    // optionsRequested(surface, itemId, anchor, kind) with kind "card" | "pill" | "row" | "listRow". The Shell hands
    // the page the function that lists an item's rows (to know whether to offer the Options hint) and,
    // while a menu opened by this page is open, the id of its item (the card keeps its lift).
    property var optionRows: null            // function (surface, itemId) -> rows
    property string optionsOpenFor: ""
    signal optionsRequested(string surface, string itemId, Item anchor, string kind)

    // A page whose items own their menu's rows (a Settings pane's devices, RUY-1176) sets this, and the
    // Shell asks it instead of the Library when the menu was opened by this page (`optionsRequested`; the
    // item id is the page's own). An object with:
    //   rows(id)         [{ id, label, icon, divider }] of the item, as OptionsMenu takes them
    //   title(id)        the menu's title: a string, or { name, tail } for a device's name whose address tail stays whole
    //   note(id)         the note under the last row ("" for none)
    //   run(id, action)  a row was chosen (the menu has closed and the focus is on the item)
    //   exists(id)       whether the item is still there; false closes the menu, the page moves its focus
    // `rows`, `note` and `exists` are read in bindings: they follow what they read. null: the Library's items.
    property var surfaceOptions: null

    // A page moves the focus only while it has it, and settles when it gets it back (RUY-2096): under "Who's playing?", the
    // Hub, a page or a dialog over it, its content comes and goes without a word. So a page never calls `focusContent()` for
    // a change that comes by itself (an answer, a job, a drive, its own opening): it asks `settleFocus` after the change, or
    // `toContent()` to start over on the content. Both wait for the focus.

    // Gives the focus to what the page starts on; a page whose content comes and goes has its own.
    function focusContent() {}
    // The items of the page that hold the focus for want of something better: its own scope, a grid with no card left.
    property var idleHolders: []
    property bool contentWanted: false
    // After a change of the content: the focus goes to the content when only the page or an idle holder has it, or an item
    // that has gone.
    function settleFocus() {
        if (!activeFocus)
            return
        const holder = Window.activeFocusItem
        if (contentWanted || holder === page || !holder.visible || !holder.enabled || idleHolders.includes(holder)) {
            contentWanted = false
            focusContent()
        }
    }
    // The focus goes to the content, wherever in the page it is: now, or when the page gets it back.
    function toContent() {
        contentWanted = true
        Qt.callLater(settleFocus)
    }
    onActiveFocusChanged: if (activeFocus) Qt.callLater(settleFocus)

    // Whether a Library item runs for the signed-in profile, set by the Shell: function (itemId) -> "running" |
    // "closing" | "". A grid of cards shows the state as the card's pill and the Apps page lists running ones first.
    property var itemRunState: null

    // Which pads the run of an app started with, set by the Shell: function (appId) -> "match" | "xbox" | "unknown" |
    // "" (it does not run). The game options page (RUY-2303).
    property var appRunPads: null

    // The Shell's Uninstall dialog (02 §1.7, RUY-499): the Options menu and the app page share it.
    property UninstallConfirm uninstallConfirm: null

    // The Shell's runner of a game card's action, function (itemId, action): the game page's Close app (RUY-524).
    property var runOption: null
    // The Shell's one Play decision (Shell.playGame, RUY-1416): function (itemId, playWith, openPicker); the game page's
    // Play and a manager app's RomsManage.Play both go through it.
    property var playGame: null
    // The Shell's one answer to Accept on a Library item (Shell.acceptItem, RUY-1703): function (itemId), true when it starts or comes back; the grids' cards and
    // the package page's Play.
    property var acceptItem: null

    signal backRequested()
    // Ask the shell to push another page over this one (a detail page, T-111).
    signal openRequested(string key, var params)
    // Up that no content item handled (the top row of the content): the shell moves focus to the
    // section nav when it shows over this page. LB/RB: the next/previous section (direction +1/-1).
    signal upFromTop()
    signal stepRequested(int direction)

    // A title too long for the safe area elides at its right edge (RUY-1706: "Apps that play <a long system name>").
    // Measured here, not by `elide` on the Text: an eliding Text lays out on its first polish, so for a moment it has
    // no height and the content area (and the Store's rows on screen) start higher than they stay (T-377).
    // The width the drawn title is cut for, with room to spare: what FontMetrics measures is not always what is drawn.
    readonly property real titleRoom: Math.max(0, page.width - 2 * page.marginX - page.leadRoom - Theme.spaceXs * page.u)
    TextMetrics {
        id: wordsWidth
        font: heading.font
        text: page.title.slice(page.titleSubject.length)
    }
    TextMetrics {
        id: subjectFit
        font: heading.font
        text: page.titleSubject
        elide: Text.ElideRight
        elideWidth: Math.max(page.titleRoom / 2, page.titleRoom - wordsWidth.advanceWidth)
    }
    TextMetrics {
        id: titleFit
        font: heading.font
        text: page.titleSubject === "" ? page.title : subjectFit.elidedText.replace(/\s+…$/, "…") + wordsWidth.text
        elide: Text.ElideRight
        elideWidth: page.titleRoom
    }

    PageTitle {
        id: heading
        objectName: "pageTitle"
        marginX: page.marginX + page.leadRoom
        marginY: page.marginY
        u: page.u
        visible: !page.ownScreen
        text: page.width > 0 ? titleFit.elidedText : page.title
        Accessible.role: Accessible.Heading
        Accessible.name: page.title            // whole, also where the words drawn are cut
        opacity: page.headOpacity
    }

    Loader {
        id: titleLeadSlot
        x: page.marginX
        anchors.verticalCenter: heading.verticalCenter
        active: page.titleLead !== null && !page.ownScreen
        sourceComponent: page.titleLead
        opacity: page.headOpacity
    }

    Item {
        id: contentArea
        anchors {
            left: parent.left; leftMargin: page.marginX
            right: parent.right; rightMargin: page.marginX
            top: page.ownScreen ? parent.top : heading.bottom; topMargin: page.ownScreen ? 0 : Theme.spaceL * page.u
            bottom: parent.bottom; bottomMargin: page.marginY + Theme.hintBand(page.u)   // clear of the hint bar
        }
    }

    // Back, the nav hand-offs (Up from the top, LB/RB) are handled here; everything else bubbles
    // up (the shell opens the Guide overlay from any page). Content items that use Up or
    // LB/RB themselves accept the key first.
    Keys.onPressed: event => {
        if (BackKey.isBackOrBackspace(event.key)) {
            // A held Back leaves one level: its repeats, also of the press that closed a dialog over this page, do nothing.
            ControlState.once(event, () => { Sfx.back(); page.backRequested() })
        } else if (event.key === Qt.Key_Up) {
            page.upFromTop()
            event.accepted = true
        } else if (event.key === Qt.Key_PageDown || event.key === Qt.Key_PageUp) {
            page.stepRequested(event.key === Qt.Key_PageDown ? 1 : -1)
            event.accepted = true
        }
    }
}
