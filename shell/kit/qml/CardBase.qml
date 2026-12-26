pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// The base of the art cards (04 §5.2, RUY-1954): `ArtCard` (16:9, the title on the art) and `CoverCard` (2:3, the caption
// under the art). It holds everything the cards share: the item, its state and the state pill in words, the art itself
// (AppArt: the picture, else the initial on a tint from the id hash), the card focus (ring, scale, lift shadow, top sheen
// and a one-time glare: 04 §3.8), the Hold ring, the options mark, the Accept pulse and the accessible name. A card adds its proportions and
// its caption. A new mark or state of a card goes here once. The owner sets `focused` from its view and handles Accept.
Item {
    id: card

    property real u: 1
    // The item's id, title and states in one object, for an owner that has them so; each can also be set by itself.
    property CardFacts facts: null
    property string itemId: facts ? facts.itemId : ""
    property string title: facts ? facts.title : ""
    property string picture      // path or URL, may be empty
    property string icon         // the item's own icon, drawn when there is no picture (04 §5.6, §5.13; `iconShare`: how large)
    property bool focused: false
    // Its Options menu is open (04 §5, 02 §1.7): the card keeps its lift (scale, shadow, sheen, glow) but
    // not the ring, so the menu's ring is the only one on screen. The owner sets it before the menu takes
    // the focus, so the card does not blink.
    property bool anchored: false
    // The Hold ring (HoldRing) on the art while the owner holds Accept on this card.
    property bool holdShown: false
    property real holdProgress: 0
    // The options button opens a menu on it: the options mark (OptionsMark) shows while it is focused, and goes for the menu
    // and the Hold ring. The owner sets it from the rule that puts Options in its hint bar.
    property bool optionsOffered: false
    // It is picked up to be moved (04 §5.7): larger, above every other card, over a deeper shadow, with the Moving badge in
    // place of the state pill (a small cover has no room for both; the pill is back at the drop). Internal (RUY-2077): this is
    // the look only. The owner moves the card, keeps the focus on it, dims the others and sets the place that the badge says.
    property bool lifted: false
    property int movePlace: 0       // from 1, of `moveCount`
    property int moveCount: 0
    readonly property bool lit: focused || anchored || lifted
    property bool running: facts ? facts.running : false
    property bool closing: facts ? facts.closing : false    // Close app was asked and the game has not ended yet (T-458)
    property bool installing: false
    property int installPercent: 0
    // Its files are not there now (a ROM set with a member on an absent drive, RUY-144): the pill says so.
    property bool unavailable: facts ? facts.unavailable : false
    // Unavailable comes at once and goes with the short fade, and so does a `detail` that ends with it (04 §5.18): the files are
    // back, the card stays where it is. Only the state on the card fades: one that another state replaced is gone.
    property real unavailableShown: 0
    NumberAnimation { id: unavailableFade; target: card; property: "unavailableShown"; to: 0; duration: Theme.focusMs }
    onStateTextChanged: {
        const stated = unavailable && !closing && !running && !installing
        if (!stated && stateText === "" && unavailableShown === 1) {
            unavailableFade.start()
            return
        }
        unavailableFade.stop()
        unavailableShown = stated ? 1 : 0
    }
    readonly property string unavailableText: qsTr("Unavailable", "A card's state pill: the game's files are not connected")
    // A .play port of a game the player has no copy of yet (requires.rom with no match, RUY-1986, 04 §5.10): the pill says
    // so. It comes last of the states the player can fix: Unavailable wins over it.
    property bool needsCopy: facts ? facts.needsCopy : false
    // Its record has no match in the identification tables (a ROM game with `identified` false, RUY-1409): the pill says
    // so in `warning`. Unavailable wins over it (a state the player can fix by plugging a drive in comes first).
    property bool unidentified: false
    // One caption line under the title: a system tile's game count (04 §5.6), a disc set's discs; "" for none. The shell's
    // game cards set none (RUY-1870). Each card draws it its own way; it is part of the accessible name.
    property string detail

    // The name with the game's region, which tells two versions apart: what a screen reader says and FocusedName shows. A title
    // from the identification database names its region in brackets; one the player gave may not.
    property string region: facts ? facts.region : ""
    readonly property string fullName: region === "" || words((title.match(/[(\[][^)\]]*/g) ?? []).join(" ")).includes(words(region))
        ? title : title + " (" + region + ")"
    // `text` as lower case words with one space around each.
    function words(text) {
        return " " + text.toLowerCase().split(/[\s,()\[\]]+/).filter(w => w !== "").join(" ") + " "
    }
    // The owner hides the pill where it would stand in the way (a dimmed card under FocusedName, 04 §5.13); the accessible
    // name keeps the state.
    property bool pillOffered: true

    // Its art is drawn somewhere else for the moment (the shell's CoverMove): the art, its shadow and its ring are not drawn here.
    property bool away: false

    // The art is the card's top `artHeight` px, as wide as the card: all of it unless the card has a caption under the art.
    property real artHeight: height
    readonly property alias artRadius: art.radius      // one radius for the picture, the shadow's cut-out and the ring (T-314)
    readonly property alias artItem: art               // for the shell's CoverMove, which takes its place on the screen
    // What a card draws on its art: above the focus layers, under the state pill.
    property alias artContent: onArt.data
    property alias monogramTop: art.monogramTop
    property alias cropKeep: art.cropKeep
    property alias iconShare: art.iconShare
    property alias artOpacity: art.artOpacity      // the art alone; what lies on it keeps full strength
    property alias decodeSize: art.decodeSize

    readonly property string stateText: closing ? qsTr("Closing")
                                      : running ? qsTr("Running")
                                      : installing ? qsTr("Install %1 %", "A card's state pill: how much of the install is done").arg(installPercent)
                                      : unavailable ? unavailableText
                                      : needsCopy ? qsTr("Copy needed", "A card's state pill: a port that plays the player's own copy of a game, which the player has not added yet")
                                      : unidentified ? qsTr("Not identified", "A card's state pill: the ROM game has no match in the game database yet") : ""

    // The same as a picture, for a cover that is too narrow for the word (04 §5 Badge).
    readonly property string stateGlyph: closing ? "close" : running ? "play_arrow" : installing ? "download"
                                       : unavailable ? "link_off" : needsCopy ? "note_add" : unidentified ? "help" : ""

    scale: lifted ? Theme.liftScale : lit ? Theme.focusScale : 1.0
    z: lifted ? 2 : lit ? 1 : 0
    Behavior on scale { NumberAnimation { duration: Theme.focusMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide } }

    Accessible.role: Accessible.Button
    Accessible.name: [fullName, detail, stateText].filter(t => (t ?? "").length > 0).join(", ")

    // Accept feedback, run by the owner. It shrinks the art, not the card, so it does not fight
    // the focus scale; skipped under reduced motion (the launch toast that follows is the feedback).
    function pulse() {
        if (!Theme.reducedMotion)
            pulseAnimation.restart()
    }

    SequentialAnimation {
        id: pulseAnimation
        objectName: "pulseAnimation"
        NumberAnimation { target: art; property: "scale"; to: Theme.pulseScale; duration: Theme.pulseDownMs; easing.type: Easing.OutQuad }
        NumberAnimation { target: art; property: "scale"; to: 1.0; duration: Theme.pulseUpMs; easing.type: Easing.OutBack; easing.overshoot: Theme.popOvershoot }
    }

    GlassShadow {
        id: liftShadow
        objectName: "cardLiftShadow"
        anchors.fill: art         // the art, not a caption under it
        u: card.u
        radius: art.radius
        kind: card.lifted ? "move" : "lift"
        active: card.lit
        visible: opacity > 0 && !card.away
        glow: art.glowColor       // the colour of the picture (T-281): the lift shadow takes it, and a halo on High
        glowStrength: art.glowStrength
        halo: true
        scale: art.scale          // the Accept pulse shrinks the art; the shadow follows it
    }

    AppArt {
        id: art
        anchors { left: parent.left; right: parent.right; top: parent.top }
        height: card.artHeight
        visible: !card.away
        u: card.u
        appId: card.itemId
        appName: card.title
        picture: card.picture
        icon: card.icon
        glowing: true

        CardFocusLayers {
            id: focusLayers
            objectName: "cardFocusLayers"
            anchors.fill: parent
            u: card.u
            radius: art.radius
            focused: card.lit
        }

        Item {
            id: onArt
            anchors.fill: parent
        }

        Badge {
            objectName: "artCardPill"
            anchors { right: parent.right; top: parent.top; margins: Theme.spaceXs * card.u }
            // Never wider than the art. The words are chosen to fit the small cover in every language (04 §5.9); where they do
            // not (a large UI size) the state's glyph says it, and the accessible name has the word.
            maxWidth: card.width - 2 * Theme.spaceXs * card.u
            readonly property bool leaving: card.stateText === "" && card.unavailableShown > 0
            glyph: leaving ? "link_off" : card.stateGlyph
            u: card.u
            visible: card.pillOffered && (card.stateText.length > 0 || leaving) && !card.lifted
            opacity: leaving ? card.unavailableShown : 1
            solid: true             // its own opaque fill: readable over any art tint (04 §5)
            text: leaving ? card.unavailableText : card.stateText
            kind: card.closing ? "neutral" : card.running ? "success" : card.installing ? "info"
                : card.unavailable ? "neutral" : card.unidentified ? "warning" : "neutral"
        }

        Loader {
            anchors { left: parent.left; top: parent.top; margins: Theme.spaceXs * card.u }
            active: card.lifted
            sourceComponent: MovingBadge {
                objectName: "cardMovingBadge"
                maxWidth: card.width - 2 * Theme.spaceXs * card.u     // a 224 u cover: English whole, Turkish up to 9 places
                place: card.movePlace
                count: card.moveCount
                u: card.u
            }
        }

        OptionsMark {
            objectName: "cardOptionsMark"
            anchors { right: parent.right; bottom: parent.bottom; margins: Theme.spaceXs * card.u }
            u: card.u
            onArt: true
            shown: card.optionsOffered && card.focused && !card.anchored && !card.holdShown && !card.lifted
        }
    }

    // The long-press feedback, centred on the art (the ring below stays the last child: it lies on top of all).
    HoldRing {
        objectName: "cardHoldRing"
        anchors.centerIn: art
        u: card.u
        shown: card.holdShown
        progress: card.holdProgress
    }

    // The focus ring (04 §4): its own item above the picture, what lies on it, the badge and the card
    // layers (a border on the art would be covered by the picture). It follows the art's scale, so
    // the Accept pulse shrinks it with the art.
    ArtRing {
        objectName: "cardRing"
        anchors.fill: art
        scale: art.scale
        radius: art.radius
        u: card.u
        shown: (card.focused || card.lifted) && !card.anchored && !card.away
    }
}
