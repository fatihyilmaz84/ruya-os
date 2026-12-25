import QtQuick

// The Ruya Hub's tabs (02 §1.6 "Target", 04 §5.11, RUY-2030): which tabs there are, their order, their names and glyphs,
// which one is on screen and how a step moves. Draws nothing and holds no focus. The lists are in the order of `keys` and are
// what the kit's `TabBar` takes under the same names.
//
// To add a tab: its key in `order`, its name and glyph in `nameOf` and `iconOf`, and its condition in `keys` when it is not
// always there.
QtObject {
    id: tabs

    // An app is in front (under the Hub), and it is a game (or may be, `QuickMenu.appKind`; read only while `hasApp`).
    property bool hasApp: false
    property bool frontIsGame: true
    property bool quietMode: false
    property int unread: 0                  // unread notifications
    property bool downloading: false
    property bool downloadsBuilt: false     // the Downloads tab has its list (RUY-2037 turns it on)

    readonly property var order: ["apps", "notifications", "downloads", "performance", "audio", "controllers", "power"]
    // The overlay is drawn only over games (RUY-1856): its tab is left out while another app is in front.
    readonly property bool performanceShown: !hasApp || frontIsGame
    // The tabs there are now. A new array only when one comes or goes, so the pills of the bar are not built again for less.
    readonly property var keys: order.filter(k => k === "downloads" ? downloadsBuilt : k === "performance" ? performanceShown : true)

    readonly property var labels: keys.map(k => nameOf(k))
    readonly property var icons: keys.map(k => iconOf(k))
    // The tabs with a dot: something is going on there. Never the current one, its content says it.
    readonly property var badgeKeys: keys.filter(k => k !== current && (k === "notifications" ? unread > 0 : k === "downloads" && downloading))
    // The accessible name of a tab while it has the dot ("" for a tab that never has one).
    readonly property var badgeLabels: keys.map(k => k === "notifications" ? qsTr("%1, new").arg(nameOf(k))
                                                   : k === "downloads" ? qsTr("%1, downloading").arg(nameOf(k)) : "")

    // The tab on screen, its place in `keys`, and the side the last change came from: +1 a tab further right, -1 further left,
    // 0 no side (`reset`, a tab that went). `direction` is set first, so a handler of `current` reads it.
    readonly property string current: at.key
    readonly property int currentIndex: at.index
    readonly property int direction: at.direction
    component Place: QtObject {
        property int direction: 0
        property int index: 0
        property string key: "apps"
    }
    readonly property Place at: Place {}

    function nameOf(key) {
        switch (key) {
        case "apps": return qsTr("Apps")
        case "notifications": return qsTr("Notifications")
        case "downloads": return qsTr("Downloads")
        case "performance": return qsTr("Performance")
        case "audio": return qsTr("Audio")
        case "controllers": return qsTr("Controllers")
        case "power": return qsTr("Settings & power")
        }
        return ""
    }
    function iconOf(key) {
        switch (key) {
        case "apps": return "apps"
        case "notifications": return quietMode ? "notifications_paused" : "notifications"
        case "downloads": return "download"
        case "performance": return "monitoring"
        case "audio": return "volume_up"
        case "controllers": return "sports_esports"
        case "power": return "power_settings_new"
        }
        return ""
    }

    function put(index, direction) {
        at.direction = direction
        at.index = index
        at.key = keys[index]
    }
    // The first tab: every open of the Hub starts there.
    function reset() { put(0, 0) }
    // The tab with this key; false when there is none or it is the current one.
    function select(key) {
        const to = keys.indexOf(key)
        if (to < 0 || key === current)
            return false
        put(to, to > at.index ? 1 : -1)
        return true
    }
    // `delta` tabs further, stopping at both ends; false when it did not move.
    function step(delta) {
        return select(keys[Math.max(0, Math.min(keys.length - 1, at.index + delta))])
    }
    // A tab came or went: the current one stays; when it is the one that went, the tab that took its place, else the last.
    onKeysChanged: {
        const now = keys.indexOf(at.key)
        if (now >= 0)
            at.index = now
        else
            put(Math.min(at.index, keys.length - 1), 0)
    }
}
