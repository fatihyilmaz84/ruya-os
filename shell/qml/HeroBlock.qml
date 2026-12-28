import QtQuick
import RuyaShell

// Hero block (04 §5, the compact form of §5.7): one title line and the buttons of the focused item, over the
// hero art. Play is the primary button and takes focus first; Left/Right move to Details. Up and
// Down are the owner's: it decides what lies above and below.
FocusScope {
    id: hero

    property real u: 1
    property string itemId             // whose hero it is; "" for none
    property string title
    property string logo               // a .play app's logo (path or URL): drawn instead of the title (RUY-856, TitleLogo)
    property string primaryText
    property string secondaryText      // empty: no secondary button
    property bool primaryShown: true   // false: no Play (an item with no launch path, T-147); Details takes the focus
    property bool primaryDimmed: false // the primary's action is unavailable for now (PrimaryButton.dimmed)
    property string note               // why the primary is dimmed, a line under the title; empty: no line
    property int noteLines: 2          // how many lines it may take
    readonly property bool logoShown: logoImage.logoShown
    readonly property alias logoImage: logoImage
    readonly property alias playButton: play
    readonly property alias detailsButton: details
    readonly property alias pills: buttons     // the row of both buttons: the Options menu stands beside it
    readonly property alias titleDrawn: titleDrawn     // the place of its title or logo as drawn (while a logo loads: TitleLogo.drawnWidth)
    readonly property alias drawn: drawn       // the place of what it really draws: its title or logo and its buttons, not its whole width
    // The item has an Options menu (02 §1.7): Accept acts on release and a long press opens the menu
    // (`optionsRequested`, with the focused button); false (an empty library): Accept acts on press.
    property bool holdEnabled: false
    // The button whose menu is open: it keeps its look but not its ring (the owner clears it on close).
    property Item anchoredItem: null

    // The note goes with the fade of a drive that is back (04 §5.18), and keeps its room until then.
    AwayFade { id: noteFade; text: hero.note }
    onItemIdChanged: noteFade.another()

    signal primaryAccepted()
    signal primaryBlocked()            // Accept while the primary is dimmed (never primaryAccepted): the owner says why
    signal secondaryAccepted()
    signal optionsRequested(Item anchor)
    signal upRequested()
    signal downRequested()

    // One height whatever it shows (04 §5.7): the title's line and the buttons keep their places when the title is
    // missing or a logo takes its place. Only a `note` makes it higher, by its lines and `spaceXs`. Where the block with
    // all `noteLines` would be higher than `maxHeight` it is `tight`: the host makes it wider (fewer lines), and then the
    // title's line (with it the title or the logo) gives what is still missing, never under `typeTitle`'s size. The reason
    // is never cut.
    property real maxHeight: Infinity
    readonly property real fullTitleHeight: 110 * u // token-ok: component-local, 04 §5.7
    readonly property real noteLineHeight: 36 * u // token-ok: component-local, 04 §5.7 (line box, the game page's facts line's)
    readonly property bool tight: noteBox.visible
        && fullTitleHeight + noteLines * noteLineHeight + (Theme.spaceXs + Theme.spaceM + Theme.rowHeight) * u > maxHeight
    readonly property real underTitle: (noteBox.visible ? Theme.spaceXs * u + noteBox.height : 0) + Theme.spaceM * u
    readonly property real titleHeight: Math.max(fullTitleHeight * Theme.typeTitle / Theme.typeHero,
                                                 Math.min(fullTitleHeight, maxHeight - underTitle - Theme.rowHeight * u))
    readonly property real titleSize: Theme.typeHero * u * titleHeight / fullTitleHeight
    readonly property real buttonsTop: titleHeight + underTitle

    implicitWidth: 960 * u
    implicitHeight: buttonsTop + Theme.rowHeight * u

    // The logo takes the title's line, as wide as the block, never stretched; when the name stands there: TitleLogo.
    TitleLogo {
        id: logoImage
        objectName: "heroLogo"
        width: parent.width
        height: hero.titleHeight
        u: hero.u
        logo: hero.logo
        title: hero.title
        nameWidth: titleText.contentWidth
    }
    Text {
        id: titleText
        objectName: "heroTitle"
        visible: logoImage.nameShown
        width: parent.width
        height: hero.titleHeight
        verticalAlignment: Text.AlignVCenter
        textFormat: Text.PlainText
        text: hero.title
        color: Theme.text
        font.pixelSize: hero.titleSize
        font.weight: Theme.weightBold
        font.letterSpacing: -0.02 * hero.titleSize
        maximumLineCount: 1
        elide: Text.ElideRight
    }
    LineBox {
        id: noteBox
        line: noteText
        visible: noteFade.drawn !== ""
        opacity: noteFade.leaving ? noteFade.shown : 1
        y: hero.titleHeight + Theme.spaceXs * hero.u
        width: parent.width

        Text {
            id: noteText
            objectName: "heroNote"
            width: parent.width
            textFormat: Text.PlainText
            text: noteFade.drawn
            // The room over the rows is this line's to the pixel (HomeColumn.heroFits).
            lineHeightMode: Text.FixedHeight
            lineHeight: hero.noteLineHeight
            color: Theme.text
            font.pixelSize: Theme.typeBody * hero.u
            wrapMode: Text.Wrap
            maximumLineCount: hero.noteLines
            elide: Text.ElideRight
        }
    }
    Item {
        id: titleDrawn
        width: logoImage.drawnWidth
        height: hero.titleHeight
    }
    Item {
        id: drawn
        readonly property real buttonsWidth: buttons.width + (Theme.focusRingOffset + Theme.focusRingWidth) * hero.u     // with a focus ring
        width: Math.max(buttonsWidth, noteText.visible ? noteText.contentWidth : 0, titleDrawn.width)
        height: parent.height
    }
    Row {
        id: buttons
        y: hero.buttonsTop
        spacing: Theme.spaceM * hero.u

        PrimaryButton {
            id: play
            objectName: "homePlay"
            visible: hero.primaryShown
            focus: hero.primaryShown
            u: hero.u
            text: hero.primaryText
            dimmed: hero.primaryDimmed
            acceptOnRelease: hero.holdEnabled
            anchored: hero.anchoredItem === play
            holdShown: hold.ringShown && play.activeFocus
            holdProgress: hold.ringProgress
            onActiveFocusChanged: hold.cancel()
            onAccepted: hero.primaryAccepted()
            onBlocked: hero.primaryBlocked()
        }
        SecondaryButton {
            id: details
            objectName: "homeDetails"
            visible: hero.secondaryText.length > 0
            focus: !hero.primaryShown
            u: hero.u
            text: hero.secondaryText
            acceptOnRelease: hero.holdEnabled
            anchored: hero.anchoredItem === details
            holdShown: hold.ringShown && details.activeFocus
            holdProgress: hold.ringProgress
            onActiveFocusChanged: hold.cancel()
            onAccepted: hero.secondaryAccepted()
        }
    }

    // Accept on release and the long press (AcceptHold): a tap activates the focused button as a press did (its
    // `accepted()`, or `blocked()` while it is dimmed); a long press opens the menu, dimmed or not.
    AcceptHold {
        id: hold
        objectName: "heroHold"
        active: hero.holdEnabled
        onTapped: {
            if (play.activeFocus)
                ControlState.activate(play)
            else if (details.activeFocus)
                ControlState.activate(details)
        }
        onLongPressed: hero.openOptions()
    }

    // Gives the focus to the first button, whichever had it last (coming back up from the rows).
    function focusFirst() {
        (primaryShown ? play : details).forceActiveFocus()
    }

    // The menu of the hero's item, anchored to the focused pill.
    function openOptions() {
        const button = play.activeFocus ? play : details.activeFocus ? details : null
        if (!button)
            return
        hero.anchoredItem = button
        hero.optionsRequested(button)
    }

    onActiveFocusChanged: hold.cancel()

    onPrimaryShownChanged: {
        if (!primaryShown && hero.activeFocus && details.visible)
            details.forceActiveFocus()
        else if (primaryShown && hero.activeFocus)
            play.forceActiveFocus()
    }

    // Details went while it had the focus (Home became empty): Play has it, also when the hero gets the focus back later.
    onSecondaryTextChanged: {
        if (secondaryText.length === 0 && primaryShown)
            play.focus = true
    }

    Keys.onReleased: event => {
        if (hero.holdEnabled && hold.release(event))
            event.accepted = true
    }

    Keys.onPressed: event => {
        if (hero.holdEnabled && hold.press(event)) {
            event.accepted = true
            return
        }
        if (hero.holdEnabled && event.key === Qt.Key_Menu) {
            if (!event.isAutoRepeat)
                hero.openOptions()
            event.accepted = true
            return
        }
        // Left/Right are visual: under a mirrored layout Play's neighbour is on its left.
        const toDetails = hero.LayoutMirroring.enabled ? Qt.Key_Left : Qt.Key_Right
        const toPlay = hero.LayoutMirroring.enabled ? Qt.Key_Right : Qt.Key_Left
        if (event.key === toDetails && play.activeFocus && details.visible) {
            Sfx.navigate()
            details.forceActiveFocus()
            event.accepted = true
        } else if (event.key === toPlay && details.activeFocus && play.visible) {
            Sfx.navigate()
            play.forceActiveFocus()
            event.accepted = true
        } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right) {
            event.accepted = true          // the ends of the row
        } else if (event.key === Qt.Key_Up) {
            hero.upRequested()
            event.accepted = true
        } else if (event.key === Qt.Key_Down) {
            hero.downRequested()
            event.accepted = true
        }
    }
}
