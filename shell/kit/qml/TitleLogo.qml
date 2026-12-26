import QtQuick
import RuyaKit

// A title's logo in the place of its name (04 §5.4 ".play art on Home and the game page"; RUY-856, RUY-2348): the picture and
// the one rule of when the name stands there instead. Users: Home's hero (HeroBlock) and GameHeader. The owner gives it
// the place of the title and draws the name itself, `visible: logo.nameShown`.
//
//   logo        a path or URL, "" for none
//   title       the name, for a screen reader: it has it from the logo while that loads and shows, else from the name
//   nameWidth   how wide the name is drawn
//
//   nameShown   the name is drawn: there is no logo, it cannot be loaded, or it takes longer than `nameWaitMs`
//   logoShown   the logo is drawn. While neither is, the logo loads and its place is empty
//   drawnWidth  how much of the place is taken, from the left
Image {
    id: logoImage

    property real u: 1
    property string logo
    property string title
    property real nameWidth: 0

    // How long the place may stay empty (04 §5.4). Not multiplied by motionScale: it waits for a file, it is no motion.
    readonly property int nameWaitMs: 500
    readonly property bool logoShown: logo !== "" && status === Image.Ready
    // An address that is none leaves the picture at Null: it neither loads nor fails.
    readonly property bool nameShown: logo === "" || status === Image.Null || status === Image.Error || (late && !logoShown)
    // While it loads, the widest a package's logo may be (4:1): what stands beside the title makes room for it at once.
    readonly property real drawnWidth: nameShown ? nameWidth : logoShown ? paintedWidth : Math.min(width, 4 * height)

    property bool late: false
    readonly property bool loading: status === Image.Loading

    // Each load has its own wait; from one that still loads to the next, `loading` does not change.
    function startWait() {
        late = false
        if (loading)
            nameWait.restart()
        else
            nameWait.stop()
    }
    onSourceChanged: startWait()
    onLoadingChanged: startWait()

    Timer {
        id: nameWait
        interval: logoImage.nameWaitMs
        onTriggered: logoImage.late = true
    }

    visible: !nameShown
    horizontalAlignment: Image.AlignLeft
    fillMode: Image.PreserveAspectFit
    asynchronous: true
    source: CoverArt.urlOf(logo)
    sourceSize.height: Math.ceil(110 * u * Screen.devicePixelRatio) // token-ok: component-local, 04 §5.7, §5.16 "Title" (line box)
    Accessible.role: Accessible.StaticText
    Accessible.name: title
}
