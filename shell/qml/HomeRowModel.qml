import QtQuick

// Which rows Home shows and what is in them (02 §1.10, RUY-1881), as `HomeColumn` takes them. Only data in, only data out:
// the Library's list, what runs, the profile's stored Home (Library1 GetHome) and the time. A row with nothing in it is left
// to the column, which does not show it.
//
// Each row's ids pass through one string, so `rows` is made again only when a row's content changes and not on every read of
// the library or every minute of the clock.
QtObject {
    id: model

    property var items: []              // Library.items: last played first, then by title
    property var runningIds: []         // the items that run for the signed-in profile, in any installation
    property var layout: []             // Library.homeRows: [{ id, hidden }] in the player's order; [] until it is read
    property var pinnedIds: []          // Library.pinnedIds, in the player's order
    property var hiddenIds: []          // Library.hiddenItemIds
    property real nowMs: 0              // ms since the epoch

    readonly property int limit: 8                      // Continue playing and Recently added; Pinned has none
    readonly property real newForMs: 14 * 86400000      // how long an item counts as recently added

    readonly property var rows: {
        const contents = {
            "continue": { title: nothingPlayed ? qsTr("Installed") : qsTr("Continue playing"), ids: listOf(continueKey) },
            "pinned": { title: qsTr("Pinned"), ids: listOf(pinnedKey) },
            "added": { title: qsTr("Recently added"), ids: listOf(addedKey) }
        }
        // A row this shell cannot draw (an app's, or one of a later version) is passed over.
        return listOf(layoutKey).filter(id => contents[id] !== undefined)
                                .map(id => ({ id: id, title: contents[id].title, ids: contents[id].ids }))
    }

    // Nothing was played yet: Continue playing shows what is installed, under that title. Decided before anything is hidden,
    // or hiding the one played game would change the title.
    readonly property bool nothingPlayed: !items.some(i => i.lastPlayed > 0)

    // The item that holds each installation. The pins and the hidden items name items, but when two installations are linked or
    // parted the list and the stored Home are read one after the other: until both are in, one can name the other's
    // installation.
    readonly property var holders: {
        const out = new Map()
        for (const item of items) {
            for (const installation of item.installations ?? [])
                out.set(installation.id, item.id)
        }
        for (const item of items)
            out.set(item.id, item.id)
        return out
    }
    readonly property var shownItems: {
        const hidden = new Set(hiddenIds.map(id => holders.get(id)))
        return items.filter(i => !hidden.has(i.id))
    }

    readonly property string layoutKey: keyOf(layout.filter(r => !r.hidden).map(r => r.id))
    readonly property string continueKey: {
        const running = shownItems.filter(i => runningIds.includes(i.id))
        const rest = shownItems.filter(i => (nothingPlayed || i.lastPlayed > 0) && !runningIds.includes(i.id))
        return keyOf(running.concat(rest).slice(0, limit).map(i => i.id))
    }
    readonly property string pinnedKey: {
        const shown = new Set(shownItems.map(i => i.id))
        return keyOf([...new Set(pinnedIds.map(id => holders.get(id)))].filter(id => shown.has(id)))
    }
    // `added` is 0 for an item the library cannot date. One that runs is being played, whenever its `lastPlayed` arrives.
    // What the first row shows as "Installed" is not here a second time (owner, RUY-2089); hidden, that row shows nothing.
    readonly property string addedKey: {
        const above = new Set(listOf(layoutKey).includes("continue") ? listOf(continueKey) : [])
        return keyOf(shownItems.filter(i => i.added > 0 && !(i.lastPlayed > 0) && !runningIds.includes(i.id)
                                            && !above.has(i.id) && nowMs - i.added * 1000 < newForMs)
                               .sort((a, b) => b.added - a.added).slice(0, limit).map(i => i.id))
    }

    // Whether item `id` is pinned to Home, or hidden from it, through any of its installations.
    function isPinned(id) {
        return pinnedIds.some(p => holders.get(p) === id)
    }
    function isHidden(id) {
        return hiddenIds.some(h => holders.get(h) === id)
    }

    function keyOf(ids) {
        return ids.join("|")
    }
    function listOf(key) {
        return key === "" ? [] : key.split("|")
    }
}
