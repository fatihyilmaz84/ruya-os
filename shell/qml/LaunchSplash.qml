pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Effects
import RuyaShell

// Launch splash (04 §5, §5.1, T-147): from Accept on Play until the app's first window. The app's art
// takes the whole screen (it scales 1.0 -> 1.04 and a blurred copy fades in over `launchMs`; the
// Performance tier draws no blur; a ROM's own screen, `pixelArt`, stays sharp and still), the title and a status
// line sit bottom left, three dots show
// that something is happening. It is modal: it takes the focus and every key (Guide is the
// shell's before it). After the shell's 20 s without a window it says
// "Still starting" and offers Close, which has the focus (A on it, or B anywhere).
// Closing mode (T-458, RUY-736): after Close game. Nothing to press until the shell's `forceQuitAfterMs`
// (5 s) without the game's end; then it is `stuck`: "<title> is not responding", "Force quit loses unsaved
// progress.", and Force quit, which has the focus (A on it), or Wait at Home (B anywhere).
// Reduced motion: `launchMs` is 0, so it appears and goes as a cut, and the dots stand still.
FocusScope {
    id: splash

    property real u: 1
    property bool shown: false
    // The art's scale once shown (`zoom` is its scale now). Pixel art keeps its whole multiple (04 §5.16).
    readonly property real shownZoom: pixelArt ? 1 : 1.04
    property string appId
    property string title
    property string picture       // hero or tile path, may be empty (then the generated art)
    property bool pixelArt: false // the picture is a ROM's own screen: sharp, no zoom and no blur
    property bool started: false  // Session1 said ok: "Starting..."
    property bool slow: false     // 20 s without a window: "Still starting" and Close
    // Closing mode (T-458): Close game was chosen. The line says "Closing <title>…", the dots run, there
    // is nothing to press (Back does not leave it; the shell ends it when the game has ended).
    property bool closing: false
    // Closing and the game has not ended in `forceQuitAfterMs` (RUY-736): it offers Force quit (A) and
    // Wait at Home (B); the text is still, the dots stand still and hide (a screen that waits).
    property bool stuck: false
    // Force quit was asked and the end has not come yet (RUY-736): "Force quitting <title>…", nothing to press.
    property bool killing: false
    readonly property bool offersForceQuit: closing && stuck

    // What the hint bar says while the splash is up: nothing to press until it offers Close (a launch)
    // or Force quit (closing).
    readonly property var hints: offersForceQuit
                                 ? [{ action: "accept", text: qsTr("Force quit") }, { action: "back", text: qsTr("Wait at Home") }]
                                 : slow && !closing ? [{ action: "accept", text: qsTr("Close") }, { action: "back", text: qsTr("Close") }] : []
    // Any of its animations is running (tests: none under reduced motion).
    readonly property bool animating: dotsAnimation.running || zoomAnimation.running
                                      || fadeAnimation.running || blurAnimation.running
    readonly property real zoom: art.scale
    // The text block's place (RUY-1823): it stands `textBottom` above the bottom edge and has `textRoom` above that, up to the
    // safe area's top + `spaceM` (04 §5 "Launch splash", Room). `textReserve` is the most it takes in any state: the title, a
    // status line, the force-quit detail or the dots (never both: the dots stop when it is not responding), the gap, the Close /
    // Force quit button, and the gaps of the column between them.
    readonly property real textBottom: height * Theme.safeArea + Theme.spaceXxxl * u
    readonly property real textRoom: height * (1 - Theme.safeArea) - Theme.spaceM * u - textBottom
    readonly property real titleLine: titleMetrics.implicitHeight / Math.max(1, titleMetrics.lineCount)
    readonly property real textReserve: {
        const under = launchStatus.implicitHeight + Math.max(launchDetail.implicitHeight, dotRow.implicitHeight)
                      + buttonGap.full + Math.max(closeButton.implicitHeight, forceQuitButton.implicitHeight) + 4 * column.spacing
        return under + Math.min(titleMetrics.implicitHeight, Math.max(textRoom - under, titleLine * Theme.typeDisplay / Theme.typeHero))
    }
    // What shows under the title now, with the whole gap above the button.
    readonly property real underTitle: {
        let under = buttonGap.visible ? buttonGap.full + column.spacing : 0
        for (const part of [launchStatus, launchDetail, dotRow, closeButton, forceQuitButton])
            under += part.visible ? part.implicitHeight + column.spacing : 0
        return under
    }
    // Where that has no room, the title gives way first: 1 is one line, 2 one line of `typeDisplay`. What is still missing then
    // (a few px at 200 % with a 10 % safe area) comes out of the gap above the button; no words get smaller.
    readonly property int titleStep: titleMetrics.implicitHeight + underTitle <= textRoom ? 0 : titleLine + underTitle <= textRoom ? 1 : 2
    readonly property alias closeButton: closeButton
    readonly property alias forceQuitButton: forceQuitButton
    // The dots breathe while something is happening: not on a launch that is slow, not on a stuck close.
    readonly property bool dotsShown: closing ? !stuck : !slow

    // Position of the lit dot, 0..3 round the three dots.
    property real phase: 0
    function dotOpacity(index) {
        if (Theme.reducedMotion)
            return 1
        const d = ((phase - index) % 3 + 3) % 3
        return 0.35 + 0.65 * (1 - Math.min(d, 3 - d) / 1.5)
    }

    signal closeRequested()
    signal forceQuitRequested()     // A on Force quit (RUY-736)
    signal waitRequested()          // B while it offers Force quit: Home, the game still closing

    function focusClose() {
        closeButton.forceActiveFocus()
    }
    function focusForceQuit() {
        forceQuitButton.forceActiveFocus()
    }
    // The screen itself takes the focus, no button (Force quit was asked: it hides, and a hidden item
    // would keep the focus and its keys).
    function holdFocus() {
        forceQuitButton.focus = false
        closeButton.focus = false
        splash.forceActiveFocus()
    }

    opacity: shown ? 1 : 0
    visible: opacity > 0
    enabled: shown
    Behavior on opacity {
        NumberAnimation { id: fadeAnimation; duration: Theme.launchMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap }
    }

    Accessible.role: Accessible.Pane
    Accessible.name: offersForceQuit ? qsTr("%1 is not responding").arg(title)
                     : closing && killing ? qsTr("Force quitting %1").arg(title)
                     : closing ? qsTr("Closing %1").arg(title) : slow ? qsTr("Still starting %1").arg(title) : qsTr("Starting %1").arg(title)

    Rectangle {
        anchors.fill: parent
        color: Theme.background
    }

    AppArt {
        id: art
        objectName: "launchArt"
        anchors.fill: parent
        u: splash.u
        radius: 0
        clip: pixelArt
        monogram: false
        shimmer: false
        // A fitted portrait cover is centred in the area above the text block (its tallest state, so it never moves when the
        // status line, Close or Force quit come and go), inside the safe area, and stays there at the end of the zoom
        // (RUY-1823, AppArt.fitZoom).
        fitMarginX: splash.width * Theme.safeArea
        fitMarginTop: splash.height * Theme.safeArea
        fitMarginBottom: Math.max(splash.height * Theme.safeArea, splash.textBottom + splash.textReserve + Theme.spaceL * splash.u)
        fitZoom: splash.shownZoom
        appId: splash.appId
        appName: splash.title
        pixelArt: splash.pixelArt
        picture: splash.picture
        scale: splash.shown ? splash.shownZoom : 1.0
        Behavior on scale {
            NumberAnimation { id: zoomAnimation; duration: Theme.launchMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide }
        }
    }

    // The blurred copy (04 §3.6): a quarter-size texture of the art, one blur, faded in over launchMs.
    // None on the Performance tier (blurMax 0).
    property real blurAmount: shown ? 1 : 0
    Behavior on blurAmount {
        NumberAnimation { id: blurAnimation; duration: Theme.launchMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap }
    }
    Loader {
        id: blurLoader
        objectName: "launchBlurLoader"
        anchors.fill: parent
        active: Theme.blurMax > 0 && splash.visible && !art.fitted && !art.pixelArt     // both are sharp on every tier (04 §5.4, §5.16)
        sourceComponent: Item {
            scale: art.scale
            ShaderEffectSource {
                id: reduced
                visible: false
                sourceItem: art
                textureSize: Qt.size(Math.max(1, splash.width / 4), Math.max(1, splash.height / 4))
            }
            MultiEffect {
                objectName: "launchBlur"
                anchors.fill: parent
                source: reduced
                opacity: splash.blurAmount
                autoPaddingEnabled: false
                blurEnabled: true
                blur: 1.0
                blurMax: Theme.blurMax
            }
        }
    }

    // The shade of Home's artwork (04 §5.7), so a launch and the way back do not change it, and the text bed under the words.
    // The bed stands at the text block's tallest state and at the end of its longest line, so it does not move when lines and
    // buttons come and go. A status line has the title in it at a third of the size: it is the longest only beside a title that
    // does not fit on one line, and then the whole column counts.
    HeroShade { anchors.fill: parent }
    TextBed {
        objectName: "launchBed"
        u: splash.u
        textRight: column.x + Math.max(titleMetrics.lineCount > 1 ? column.width : titleMetrics.contentWidth, Math.min(launchDetail.width, launchDetail.implicitWidth))
        textTop: splash.height - splash.textBottom - splash.textReserve - ThemeMath.homeArt.titleLead * splash.u
    }

    // Never drawn: the lines the title takes at its full size, up to two.
    Text {
        id: titleMetrics
        visible: false
        width: column.width
        textFormat: Text.PlainText
        text: splash.title
        font.pixelSize: Theme.typeHero * splash.u
        font.weight: Theme.weightBold
        wrapMode: Text.WordWrap
        maximumLineCount: 2
        elide: Text.ElideRight
    }
    Column {
        id: column
        anchors {
            left: parent.left; leftMargin: splash.width * Theme.safeArea
            bottom: parent.bottom; bottomMargin: splash.textBottom
        }
        width: Math.min(960 * splash.u, splash.width * 0.55)
        spacing: Theme.spaceS * splash.u

        Text {
            id: launchTitle
            objectName: "launchTitle"
            width: parent.width
            textFormat: Text.PlainText
            text: splash.title
            color: Theme.text
            font.pixelSize: (splash.titleStep < 2 ? Theme.typeHero : Theme.typeDisplay) * splash.u
            font.weight: Theme.weightBold
            wrapMode: splash.titleStep === 0 ? Text.WordWrap : Text.NoWrap
            maximumLineCount: splash.titleStep === 0 ? 2 : 1
            elide: Text.ElideRight
        }
        NamedText {
            id: launchStatus
            objectName: "launchStatus"
            width: parent.width
            subject: splash.closing ? splash.title : ""
            words: splash.offersForceQuit ? qsTr("%1 is not responding").arg(splash.title)
                  : splash.closing && splash.killing ? qsTr("Force quitting %1…").arg(splash.title)
                  : splash.closing ? qsTr("Closing %1…").arg(splash.title)
                  : splash.slow ? qsTr("Still starting…") : (splash.started ? qsTr("Starting…") : "")
            visible: text.length > 0
            color: Theme.text
            font.pixelSize: Theme.typeBody * splash.u
        }
        Text {
            id: launchDetail
            objectName: "launchDetail"
            width: splash.width * (1 - 2 * Theme.safeArea)      // past the column where its one line is longer (Turkish at 200 %)
            textFormat: Text.PlainText
            text: qsTr("Force quit loses unsaved progress.")
            visible: splash.offersForceQuit
            color: Theme.textDim
            font.pixelSize: Theme.typeBody * splash.u
            wrapMode: Text.WordWrap
        }

        // Three dots that breathe in turn; they stand still under reduced motion and once the splash
        // says "Still starting" or "is not responding" (nothing may animate for ever on a screen that waits).
        Row {
            id: dotRow
            objectName: "launchDots"
            spacing: Theme.spaceS * splash.u
            visible: splash.dotsShown
            Repeater {
                model: 3
                Rectangle {
                    id: dot
                    required property int index
                    width: Theme.spaceM * splash.u
                    height: width
                    radius: width / 2
                    color: Theme.text
                    opacity: splash.dotOpacity(dot.index)    // the lit one is full, the others dim
                }
            }
        }

        Item {
            id: buttonGap
            readonly property real full: Theme.spaceS * splash.u
            implicitWidth: 1
            implicitHeight: Math.max(0, full - Math.max(0, launchTitle.implicitHeight + splash.underTitle - splash.textRoom))
            visible: closeButton.visible || forceQuitButton.visible
        }
        SecondaryButton {
            id: closeButton
            objectName: "launchClose"
            u: splash.u
            visible: splash.slow && !splash.closing
            text: qsTr("Close")
            onAccepted: splash.closeRequested()
        }
        SecondaryButton {
            id: forceQuitButton
            objectName: "launchForceQuit"
            u: splash.u
            visible: splash.offersForceQuit
            text: qsTr("Force quit")
            onAccepted: splash.forceQuitRequested()
        }
    }

    NumberAnimation {
        id: dotsAnimation
        target: splash
        property: "phase"
        from: 0
        to: 3
        duration: Theme.tintMs * 2
        loops: Animation.Infinite
        running: !Theme.reducedMotion && splash.shown && splash.dotsShown && splash.visible
    }

    Keys.onPressed: event => {
        if (splash.slow && !splash.closing && !event.isAutoRepeat && BackKey.isBackOrBackspace(event.key))
            splash.closeRequested()         // once it offers Close, Back closes too (the hint bar says so)
        else if (splash.offersForceQuit && !event.isAutoRepeat && BackKey.isBackOrBackspace(event.key))
            splash.waitRequested()          // B: Wait at Home (the hint bar says so)
        event.accepted = true               // locked: nothing reaches the shell underneath
    }
}
