pragma Singleton
import QtQuick
import RuyaShell

// What a page of the Library shows, and in which order (RUY-1913, 02 §1.11, 04 §5.8): the one place of the filter, search and
// sort rules of Games and Apps. Plain functions: the page (`LibraryPage`) keeps their results in bindings, so the whole
// library is read once per change of it, and filtered and sorted once per change of it or of the player's choice.
//
// A choice is one plain object, as Library1 stores it per profile and page (its View record, RUY-1914); a change makes a new one:
//   source, system   the keys of the chosen values, [] for no filter
//   query            the search words, "" for none
//   sort             "played" | "name" | "added"
//   size             "medium" | "small" (the card size; any other reads as medium)
//
// Every function with words or an order in it reads `language`: a binding that calls one follows the UI language.
QtObject {
    readonly property string language: DeviceSettings.language

    readonly property var sourceKeys: ["rom", "steam", "flatpak", "play"]
    readonly property string pc: "pc"           // the one System of all that is not a ROM

    readonly property int longestQuery: 100     // the most characters of `query` that Library1 stores

    function defaults() {
        return { source: [], system: [], query: "", sort: "played", size: "medium" }
    }

    // The choice of a page of which `stored` is kept (Library.views); undefined: nothing is.
    function choice(stored) {
        return stored === undefined ? defaults()
            : Object.assign({}, stored, { source: Array.from(stored.source), system: Array.from(stored.system) })
    }

    // ---- the library ----

    // What the rules need of each item, in the items' order. Source: ANY installation counts (a game installed from Steam and
    // the Store is in both). System: a ROM's own one, "PC" for every other installation; none for a ROM of an unknown system.
    function facts(items) {
        if (language === undefined)
            return []
        const out = []
        for (const item of items) {
            const installations = (item.installations ?? []).length > 0 ? item.installations : [item]
            const sources = []
            for (const i of installations) {
                const source = i.play === true ? "play" : i.source
                if (!sources.includes(source))
                    sources.push(source)
            }
            const systems = sources.some(s => s !== "rom") ? [pc] : []
            const system = item.romSystem ?? ""
            if (system !== "")
                systems.push(system)
            out.push({ id: item.id, title: item.title ?? "", sources: sources, systems: systems,
                       systemName: item.romSystemName || system, lastPlayed: item.lastPlayed ?? 0, added: item.added ?? 0,
                       rank: 0, folded: undefined })
        }
        const ranks = Collator.ranks(out.map(f => f.title))
        out.forEach((f, i) => f.rank = ranks[i])
        return out
    }

    // The filter values this library has: { source: [key], system: [{ key, name }] }, PC first, then the systems by name.
    function known(facts) {
        const sources = new Set()
        const systems = new Set()
        const names = new Map()
        for (const f of facts) {
            f.sources.forEach(s => sources.add(s))
            for (const s of f.systems) {
                systems.add(s)
                if (s !== pc)
                    names.set(s, f.systemName)
            }
        }
        const consoles = Array.from(names, ([key, name]) => ({ key: key, name: name }))
        const ranks = Collator.ranks(consoles.map(s => s.name))
        const order = consoles.map((s, i) => i).sort((a, b) => ranks[a] - ranks[b] || (consoles[a].key < consoles[b].key ? -1 : 1))
        return {
            source: sourceKeys.filter(s => sources.has(s)),
            system: (systems.has(pc) ? [{ key: pc, name: "PC" }] : []).concat(order.map(i => consoles[i]))
        }
    }

    // ---- the result ----

    // The ids that match `choice`, in its order. A chosen value the library does not have (any more) filters nothing: the bar
    // has no chip for it either. `running`: the ids of the items that run now.
    function ids(facts, known, choice, running) {
        const sources = choice.source.filter(s => known.source.includes(s))
        const systems = choice.system.filter(s => known.system.some(k => k.key === s))
        const words = SearchText.normalize(choice.query)
        const shown = facts.filter(f => (sources.length === 0 || f.sources.some(s => sources.includes(s)))
                                        && (systems.length === 0 || f.systems.some(s => systems.includes(s)))
                                        && (words === "" || foldedTitle(f).includes(words)))
        const busy = new Set(running)
        const byTitle = (a, b) => a.rank - b.rank || (a.id < b.id ? -1 : 1)
        switch (choice.sort) {
        case "name":
            shown.sort(byTitle)
            break
        case "added":                       // an unknown time is 0, so those come last
            shown.sort((a, b) => b.added - a.added || byTitle(a, b))
            break
        default:
            shown.sort((a, b) => busy.has(b.id) - busy.has(a.id) || b.lastPlayed - a.lastPlayed || byTitle(a, b))
        }
        return shown.map(f => f.id)
    }
    // The title as the search compares it: made at the first search, then kept with the item's facts.
    function foldedTitle(fact) {
        if (fact.folded === undefined)
            fact.folded = SearchText.normalize(fact.title)
        return fact.folded
    }

    // ---- the bar and its sheets (the kit's FilterBar) ----

    function sourceLabel(source) {
        switch (source) {
        case "rom": return qsTr("ROM", "Filter value: games of the console's ROM collection")
        case "flatpak": return qsTr("Store (Flatpak)")
        case "play": return ".play"
        }
        return InstallationText.sourceName(source)
    }

    function groups(known, choice) {
        if (language === undefined)
            return []
        const size = cardSize(choice)
        const single = (key, label, chosen) => ({ key: key, label: label, on: key === chosen })
        return [
            { key: "source", title: qsTr("Source"), kind: "multi",
              values: known.source.map(s => ({ key: s, label: sourceLabel(s), on: choice.source.includes(s) })) },
            { key: "system", title: qsTr("System", "Filter group: the consoles the games are for"), kind: "multi",
              values: known.system.map(s => ({ key: s.key, label: s.name, on: choice.system.includes(s.key) })) },
            { key: "sort", title: qsTr("Sort", "Heading over the sort orders"), kind: "single",
              values: [single("played", qsTr("Recently played"), choice.sort),
                       single("name", qsTr("Name", "Sort order"), choice.sort),
                       single("added", qsTr("Recently added"), choice.sort)] },
            { key: "size", title: qsTr("View", "Heading over the card size"), kind: "choice", label: qsTr("Card size"),
              values: [single("small", qsTr("Small"), size), single("medium", qsTr("Medium"), size)] }
        ]
    }
    function buttons() {
        if (language === undefined)
            return []
        return [{ title: qsTr("Filter"), icon: "filter_list", groupKeys: ["source", "system"] },
                { title: qsTr("Sort & view"), icon: "sort", groupKeys: ["sort", "size"] }]
    }

    function cardSize(choice) {
        return choice.size === "small" ? "small" : "medium"
    }

    // ---- the changes: each returns the new choice ----

    // Whether two choices say the same.
    function same(a, b) {
        return Object.keys(defaults()).every(key => String(a[key]) === String(b[key]))
    }
    // `key`: "source", "system", "query", "sort" or "size".
    function changed(choice, key, value) {
        const next = Object.assign({}, choice)
        next[key] = value
        return next
    }
    function toggled(choice, group, value) {
        const on = choice[group]
        return changed(choice, group, on.includes(value) ? on.filter(v => v !== value) : on.concat([value]))
    }
    // Every filter and the search words; the sort and the card size stay.
    function cleared(choice) {
        return Object.assign({}, choice, { source: [], system: [], query: "" })
    }
}
