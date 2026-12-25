pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Section nav (04 §5, §5.5): RuyaKit's TabBar of the sections (Home, Games, Apps, Media, Store, Settings) plus the
// notification bell, the last section (RUY-1136) but drawn apart, a one-pill TabBar on its own glass at `bellX`, which
// Shell sets to the left edge of the status tray (RUY-1170). `keys` stays the one list and `stepSection` the one order.
// The current section is filled with `primaryFill`; the focused pill carries the white ring. The nav is one focus item:
// it forwards each key to the bar of the current pill (Left/Right within it, Accept emits `activated(key)`, Down leaves
// downwards, LB/RB ask for the next/previous section (`stepRequested`), Back asks to go back (`backRequested`)), and
// moves between the two bars itself, at their ends.
// One instance lives in the shell's top layer and is shown on Home and the section pages.
// The glass blurs a crop of `blurSource` (the shared backdrop layer); with no blur (the
// Performance tier) it is `glassOpaque`. The words and glyphs of the pills at rest are drawn in the top bar's adaptive
// ink (TopBarInk, RUY-1136, 04 §5.5) of the art behind them through the glass (`light`, Shell's barLight): the words as
// one group (`navInk`), the bell on its own (`bellInk`), each pill with the glyph halo while its ink's art is busy;
// the current and the focused pill keep their own text colours (`onPrimary`, `text`): they are surfaces of their own.
FocusScope {
    id: nav

    property real u: 1
    // Keys only: labels follow the language. The last two are icons: the Settings gear and the bell.
    property var keys: ["home", "games", "apps", "media", "store", "settings", "notifications"]
    property string section: "home"      // the section on screen
    property int currentIndex: 0         // the pill that has (or last had) focus
    // The bell is the last key. Its own glass pill lies at `bellX` (the pill's left edge in this item's coordinates; Shell
    // puts it left of the status tray, the one place that decides it), so `width` is the words' pill only.
    readonly property string bellKey: "notifications"
    readonly property var wordKeys: keys.filter(k => k !== bellKey)
    property real bellX: 0
    readonly property real bellWidth: implicitHeight
    // The bell and its badge give way to the open Hub's tray glyphs, which lie in its place (Shell).
    property real bellOpacity: 1
    // The room Shell leaves the words (04 §5.5 "Room in the top bar"), and the width that shows all of them.
    property real maximumWidth: Infinity
    readonly property alias compactWidth: words.compactWidth
    // The most `width` is in this room, every word at its selected weight: the same on every section.
    readonly property real widestWidth: Math.min(words.widthAt(words.pillPadding), maximumWidth)
    property Item blurSource
    property real blurX: 0               // position of this item in `blurSource` coordinates
    property real blurY: 0
    // What lies behind the top bar (Shell's barLight), for the inks of the pills at rest.
    property TopBarLight light: null
    // The bell's badge and glyph (NotificationCentre): the unread count, and whether quiet mode is on.
    property int notificationCount: 0
    property bool quiet: false

    readonly property string currentKey: keys[currentIndex]
    readonly property bool onBell: currentKey === bellKey
    readonly property Item bellPill: bell.pillOf(bellKey)
    readonly property string badgeText: notificationCount > 9 ? "9+" : String(notificationCount)

    signal activated(string key)
    signal downRequested()
    signal stepRequested(int direction)
    signal backRequested()
    // Right at the last pill, the bell (Left at the first under a mirrored layout): the status tray is there (T-301).
    signal edgeRequested()

    function label(key) {
        switch (key) {
        case "home": return qsTr("Home")
        case "games": return qsTr("Games")
        case "apps": return qsTr("Apps")
        case "media": return qsTr("Media")
        case "store": return qsTr("Store")
        case "settings": return qsTr("Settings")
        case "notifications": return qsTr("Notifications")
        }
        return key
    }
    // What a screen reader says for a pill: its label; the bell adds the unread count and quiet mode.
    function accessibleLabel(key) {
        if (key !== "notifications")
            return label(key)
        return quiet ? qsTr("Notifications, %n unread, quiet mode on", "", notificationCount)
                     : qsTr("Notifications, %n unread", "", notificationCount)
    }
    // The glyph of an icon pill, "" for a word pill.
    function iconOf(key) {
        if (key === "settings")
            return "settings"
        if (key === "notifications")
            return quiet ? "notifications_paused" : "notifications"
        return ""
    }

    // The pill of a key (a word pill or the bell), or null while it is not built.
    function pillOf(key) {
        return key === bellKey ? bellPill : words.pillOf(key)
    }
    implicitWidth: words.implicitWidth
    implicitHeight: words.implicitHeight
    width: implicitWidth
    height: implicitHeight

    Accessible.role: Accessible.PageTabList
    // The nav holds focus, not its bars or pills: the name follows the current pill.
    Accessible.name: accessibleLabel(currentKey)

    // The glyph halo of a bar's pills at rest (GlyphHalo, a shell type, so it is the nav's and not the kit's).
    component Halo: GlyphHalo {
        property TopBarInk ink
        u: nav.u
        haloColor: ink ? ink.haloColor : "transparent"
    }

    // The words: the section pills on the nav's glass. Their current pill follows the nav's (on the bell it rests on the
    // last word); Left/Right within them move it, and the nav follows.
    TabBar {
        id: words
        u: nav.u
        Accessible.ignored: true
        glassName: "sectionNavGlass"
        maximumWidth: nav.maximumWidth
        keys: nav.wordKeys
        labels: nav.wordKeys.map(k => nav.accessibleLabel(k))
        icons: nav.wordKeys.map(k => nav.iconOf(k))
        selectedKey: nav.section
        focused: nav.activeFocus && !nav.onBell
        restColor: navInk.color
        restEffect: Component { Halo { ink: navInk } }
        restEffectShown: navInk.halo
        blurSource: nav.blurSource
        blurX: nav.blurX
        blurY: nav.blurY
        onCurrentIndexChanged: if (!nav.onBell) nav.currentIndex = currentIndex
        onActivated: key => nav.activated(key)
        onDownRequested: nav.downRequested()
        onStepRequested: direction => nav.stepRequested(direction)
        onBackRequested: nav.backRequested()
    }
    Binding {
        target: words
        property: "currentIndex"
        value: Math.min(nav.currentIndex, nav.wordKeys.length - 1)
    }

    // The bell: a one-pill bar, icon-only, the nav's height, on its own glass at the left of the tray (RUY-1170).
    TabBar {
        id: bell
        x: nav.bellX
        opacity: nav.bellOpacity
        u: nav.u
        Accessible.ignored: true
        glassName: "bellGlass"
        keys: [nav.bellKey]
        labels: [nav.accessibleLabel(nav.bellKey)]
        icons: [nav.iconOf(nav.bellKey)]
        filledKeys: nav.quiet ? [nav.bellKey] : []
        selectedKey: nav.section
        focused: nav.activeFocus && nav.onBell
        restColor: bellInk.color
        restEffect: Component { Halo { ink: bellInk } }
        restEffectShown: bellInk.halo
        blurSource: nav.blurSource
        blurX: nav.blurX + nav.bellX
        blurY: nav.blurY
        onActivated: key => nav.activated(key)
        onDownRequested: nav.downRequested()
        onStepRequested: direction => nav.stepRequested(direction)
        onBackRequested: nav.backRequested()
    }

    TopBarInk {
        id: navInk
        objectName: "navInk"
        light: nav.light
        under: words.pillRow
        glyphHeight: Theme.iconM * nav.u
        onGlass: true
    }
    TopBarInk {
        id: bellInk
        objectName: "bellInk"
        light: nav.light
        under: nav.bellPill
        glyphHeight: Theme.iconM * nav.u
        onGlass: true
    }

    // The bell's unread count (RUY-413): a 32 u pill over the bell pill's top right corner (three quarters of its width
    // inside the pill, a quarter of its height above it), `typeMicro` DemiBold `onPrimary` on `primaryFill`, "9+" above
    // nine, none at 0; its outline in the bar's ink keeps it apart from the art. Above the bell's layer, outside its halo.
    Rectangle {
        id: badge
        objectName: "bellBadge"
        readonly property Item bellItem: nav.bellPill
        visible: bellItem !== null && nav.notificationCount > 0
        opacity: nav.bellOpacity
        height: 32 * nav.u // token-ok: the badge's size, 04 §5 "Bell"
        width: Math.max(height, badgeLabel.implicitWidth + 2 * Theme.spaceXs * nav.u)
        radius: height / 2
        readonly property var at: ItemOffset.of(bellItem, nav)
        x: at ? at.x + bellItem.width - width * 0.75 : 0
        y: at ? at.y - height * 0.25 : 0
        color: Theme.primaryFill
        border.width: Theme.hairlineAt(nav.u)
        border.color: bellInk.color
        Text {
            id: badgeLabel
            objectName: "bellBadgeText"
            anchors.centerIn: parent
            text: nav.badgeText
            color: Theme.onPrimary
            font.pixelSize: Theme.typeMicro * nav.u
            font.weight: Theme.weightDemiBold
        }
    }

    // Moving between the bars is the nav's own step (a step within the words is the words bar's, with its sound).
    onOnBellChanged: if (activeFocus) Sfx.navigate()

    // The bar of the current pill gets each key first; what it leaves (Left/Right at its ends, Up) is the nav's.
    Keys.forwardTo: [nav.onBell ? bell : words]
    Keys.onPressed: event => {
        // Left/Right are visual: under a mirrored layout Left is the next pill.
        const step = nav.LayoutMirroring.enabled ? -1 : 1
        if (event.key === Qt.Key_Left || event.key === Qt.Key_Right) {
            const next = currentIndex + (event.key === Qt.Key_Right ? step : -step)
            if (next >= 0 && next < keys.length)
                currentIndex = next
            else if (next >= keys.length && !nav.LayoutMirroring.enabled)
                nav.edgeRequested()
            event.accepted = true
        } else if (event.key === Qt.Key_Up) {
            event.accepted = true          // the top of the screen
        }
    }
}
