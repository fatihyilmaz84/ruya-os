import QtQuick
import RuyaShell

// Hero block (04 §5): eyebrow, title, meta and the buttons of the focused item, over the hero
// art. Play is the primary button and takes focus first; Left/Right move to Details. Up and
// Down are the owner's: it decides what lies above and below.
FocusScope {
    id: hero

    property real u: 1
    property string eyebrow
    property string title
    property string logo               // a .play app's logo (path or URL): drawn instead of the title once it has loaded (RUY-856)
    property string meta
    property string primaryText
    property string secondaryText      // empty: no secondary button
    property bool primaryShown: true   // false: no Play (an item with no launch path, T-147); Details takes the focus
    property bool primaryDimmed: false // the primary's action is unavailable for now (PrimaryButton.dimmed)
    readonly property bool logoShown: logo !== "" && logoImage.status === Image.Ready
    readonly property alias logoImage: logoImage
    readonly property alias playButton: play
    readonly property alias detailsButton: details
    // The item has an Options menu (02 §1.7): Accept acts on release and a long press opens the menu
    // (`optionsRequested`, with the focused button); false (an empty library): Accept acts on press.
    property bool holdEnabled: false
    // The button whose menu is open: it keeps its look but not its ring (the owner clears it on close).
    property Item anchoredItem: null

    signal primaryAccepted()
    signal primaryBlocked()            // Accept while the primary is dimmed (never primaryAccepted): the owner says why
    signal secondaryAccepted()
    signal optionsRequested(Item anchor)
    signal upRequested()
    signal downRequested()

    implicitWidth: 960 * u
    implicitHeight: column.implicitHeight

    Column {
        id: column
        width: parent.width
        spacing: Theme.spaceS * hero.u

        Text {
            objectName: "heroEyebrow"
            width: parent.width
            visible: text.length > 0
            textFormat: Text.PlainText
            text: CapsText.upper(hero.eyebrow)
            color: Theme.text
            font.pixelSize: Theme.typeCaption * hero.u
            font.weight: Theme.weightDemiBold
            font.letterSpacing: 2 * hero.u
            elide: Text.ElideRight
        }
        // The logo takes the title's place: as high as two title lines, as wide as the block, never
        // stretched. The title stays the item's accessible name; a logo that cannot load leaves the text.
        Image {
            id: logoImage
            objectName: "heroLogo"
            visible: hero.logoShown
            width: parent.width
            height: visible ? 2 * Theme.typeHero * hero.u : 0
            horizontalAlignment: Image.AlignLeft
            fillMode: Image.PreserveAspectFit
            asynchronous: true
            source: hero.logo.length === 0 ? "" : hero.logo.startsWith("/") ? "file://" + hero.logo
                    : /^[A-Za-z]:\//.test(hero.logo) ? "file:///" + hero.logo : hero.logo
            sourceSize.height: Math.ceil(2 * Theme.typeHero * hero.u)
            Accessible.role: Accessible.StaticText
            Accessible.name: hero.title
        }
        Text {
            objectName: "heroTitle"
            visible: !hero.logoShown
            width: parent.width
            textFormat: Text.PlainText
            text: hero.title
            color: Theme.text
            font.pixelSize: Theme.typeHero * hero.u
            font.weight: Theme.weightBold
            font.letterSpacing: -0.02 * Theme.typeHero * hero.u
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            elide: Text.ElideRight
        }
        Text {
            objectName: "heroMeta"
            width: parent.width
            visible: text.length > 0
            textFormat: Text.PlainText
            text: hero.meta
            color: Theme.text
            font.pixelSize: Theme.typeBody * hero.u
            elide: Text.ElideRight
        }
        Item { width: 1; height: Theme.spaceS * hero.u }
        Row {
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
