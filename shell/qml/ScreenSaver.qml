pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The screen saver and the dark screen (T-202, 02 "Power saving").
//
// Stage "saver" (`IdleClock.stage`): a near-black ground (OLED-friendly on every theme), the
// installed apps' art drifting slowly and cross-fading, dimmed, and a small clock that moves to a
// new place every minute so that nothing stays lit in one spot. Stage "off" and "sleep": a black
// frame only (the display itself is switched off through `ScreenPower`; the frame is what the user
// sees when the platform cannot do that), with no timers and no animation running.
//
// Performance tier: no art (the ground and the moving clock). Reduced motion: the art is one still,
// dimmed frame, the clock still moves (it is not an animation, it is a jump). There is no focus
// ring and nothing here takes focus: `KeyRouter.swallowInput` (Shell) eats the first key, button or
// pointer event, so it wakes the console and reaches no page, and the page below keeps the focus it had.
Item {
    id: saver

    property real u: 1

    readonly property string stage: IdleClock.stage
    readonly property bool active: stage !== "active"
    readonly property bool dark: stage === "off" || stage === "sleep"
    // The art: the installed apps that have a picture, else every installed app (their generated art).
    readonly property var pool: {
        const withArt = Library.items.filter(i => ArtRoles.wide(i.art) !== "")
        return withArt.length > 0 ? withArt : Library.items
    }
    readonly property bool showArt: !dark && DeviceSettings.effectsQuality !== "performance" && pool.length > 0
    readonly property bool animating: stage === "saver" && Theme.ambientMotion && pool.length > 1

    // The clock's place: one of many, chosen from the minute of the day, so it differs every minute.
    // The time of day is the wall clock (IdleClock.wallNow, which the tests replace); the idle clock itself is monotonic.
    property int slot: 0
    property double shownMs: 0
    readonly property real golden: 0.6180339887
    function place(index, span) {
        const f = (index * golden) % 1
        return f * Math.max(0, span)
    }
    readonly property real clockX: Theme.safeArea * width + place(slot, width - clockLabel.width - 2 * Theme.safeArea * width)
    readonly property real clockY: Theme.safeArea * height + place(slot * 2 + 1, height - clockLabel.height - 2 * Theme.safeArea * height)

    // Which art is in front.
    property int artIndex: 0
    readonly property real zoomTo: 1.22   // the art's slow zoom ends at this scale (from 1.1)

    visible: active || opacity > 0
    opacity: active ? 1 : 0
    // Fading in is gentle; waking is immediate (the console "wakes up instantly").
    Behavior on opacity {
        enabled: saver.active
        NumberAnimation { duration: Theme.overlayMs; easing.type: Easing.OutQuad }
    }
    Accessible.role: Accessible.Pane
    Accessible.name: qsTr("Screen saver")

    Rectangle {
        anchors.fill: parent
        color: Theme.saverGround
    }

    // Two layers cross-fade; each drifts (a slow zoom and pan) while it is in front.
    Item {
        id: art
        objectName: "saverArt"
        anchors.fill: parent
        visible: saver.showArt
        opacity: Theme.saverArtOpacity          // dimmed: art on a dark ground, never at full strength
        clip: true

        Repeater {
            model: 2
            delegate: AppArt {
                id: layer
                required property int index
                objectName: "saverLayer" + index
                readonly property int pick: saver.pool.length > 0 ? (saver.artIndex + index) % saver.pool.length : 0
                readonly property bool front: (saver.artIndex % 2) === index
                readonly property var entry: saver.pool.length > 0 ? saver.pool[pick] : ({})
                u: saver.u
                width: art.width
                height: art.height
                x: drift * art.width * 0.04
                y: 0
                appId: entry.id ?? ""
                appName: entry.title ?? ""
                picture: ArtRoles.wide(entry.art)
                monogram: false
                shimmer: false
                radius: 0
                // A fitted portrait cover, whole and centred, inside the safe area even at the end of the zoom (RUY-1823).
                fitMarginX: width * Theme.safeArea
                fitMarginTop: height * Theme.safeArea
                fitMarginBottom: height * Theme.safeArea
                fitZoom: saver.zoomTo
                opacity: front ? 1 : 0
                property real drift: 0
                scale: 1.1                   // already larger than the screen, so the drift never shows an edge
                Behavior on opacity { NumberAnimation { duration: Theme.saverFadeMs } }
                SequentialAnimation on drift {
                    running: saver.animating && layer.front
                    loops: Animation.Infinite
                    NumberAnimation { from: -1; to: 1; duration: Theme.saverDriftMs; easing.type: Easing.InOutSine }
                    NumberAnimation { from: 1; to: -1; duration: Theme.saverDriftMs; easing.type: Easing.InOutSine }
                }
                NumberAnimation on scale {
                    running: saver.animating && layer.front
                    from: 1.1
                    to: saver.zoomTo
                    duration: Theme.saverZoomMs
                    easing.type: Easing.InOutSine
                }
            }
        }
    }

    // The next picture, a while after the last one. Not while the screen is dark, reduced motion
    // keeps the first frame.
    Timer {
        objectName: "saverSlides"
        interval: Theme.saverSlideMs
        repeat: true
        running: saver.animating
        onTriggered: saver.artIndex = saver.artIndex + 1
    }

    // The clock: shown while the saver is up (not on the dark screen), at a new place each minute.
    Text {
        id: clockLabel
        objectName: "saverClock"
        visible: saver.stage === "saver"
        x: saver.clockX
        y: saver.clockY
        // In the console's time zone, like the status bar (T-213): TimeZone formats it. Reading
        // clockText makes the binding run again when the zone changes or the minute turns.
        text: { TimeZone.clockText; return TimeZone.formatClock(saver.shownMs) }
        color: Theme.saverText
        font.pixelSize: Theme.typeDisplay * saver.u
        font.weight: Theme.weightDemiBold
    }

    // Looks at the clock every 20 s (the minute only has to be right to within that) while the saver
    // is up. Off with the dark screen: nothing wakes the console for a clock nobody sees.
    Timer {
        objectName: "saverTick"
        interval: 20000
        repeat: true
        running: saver.stage === "saver"
        triggeredOnStart: true
        onTriggered: {
            const wall = IdleClock.wallNow()
            saver.shownMs = wall
            saver.slot = Math.floor(wall / 60000)
        }
    }
}
