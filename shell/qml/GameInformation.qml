pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// "Information" on the game page (02 §1.8): the item's facts in two columns of flat rows, one where the page is narrow, each a focus stop.
GlideBlock {
    id: info

    heading: qsTr("Information")
    rows: Array.from({ length: changes >= 0 ? repeater.count : 0 }, (_, i) => repeater.itemAt(i)).filter(f => f).concat([steamNote])

    required property GamePageItem about

    // A fact took the focus; `row` is what must be in view for it: the last one brings the Steam note under it along.
    signal rowFocused(Item row)

    // ---- Information: the facts, in reading order; one with no value is left out ----
    readonly property var facts: {
        const out = []
        const add = (id, label, value) => {
            if (value !== undefined && value !== null && String(value) !== "")
                out.push({ id: id, label: label, value: String(value) })
        }
        if (about.isSteam) {
            add("source", qsTr("Source"), qsTr("Steam"))
            add("steamId", qsTr("Steam app ID"), about.item.id.slice(about.item.id.indexOf(":") + 1))
            add("lastPlayed", qsTr("Last played"), (about.item.lastPlayed ?? 0) > 0 ? GamePageText.dayText(about.item.lastPlayed) : "")
            return out
        }
        if (about.isRom) {    // RUY-144: what the collection knows of the entry; never a path
            add("source", qsTr("Source"), InstallationText.sourceName("rom"))
            add("system", qsTr("System"), about.item.romSystemName)
            add("stored", qsTr("Stored on", "A game's fact: the drive its files are on"), InstallationText.goneFrom(about.item) ? "" : InstallationText.driveOf(about.item))
            add("region", qsTr("Region"), about.item.romRegion)
            add("discs", qsTr("Discs"), (about.item.romDiscs ?? 1) > 1 ? about.item.romDiscs : "")
            return out
        }
        const bytes = n => (n ?? 0) > 0 ? Storage.formatBytes(n) : ""
        add("developer", qsTr("Developer"), about.app.developer)
        add("source", qsTr("Source"), about.hasRecord ? GamePageText.sourceText(about.app.source ?? "") : about.isPlay ? "" : qsTr("Flatpak"))
        add("version", qsTr("Version"), about.installed ? (about.app.installedVersion || about.app.version) : about.app.version)
        add("updated", qsTr("Updated"), (about.app.releaseDate ?? 0) > 0 ? Qt.locale(DeviceSettings.language).toString(new Date(TimeZone.formatIsoDate(about.app.releaseDate * 1000) + "T12:00:00"), "d MMM yyyy") : "")
        if (about.installed) {
            add("size", qsTr("Size on disk"), bytes(about.app.installedSize))
        } else {
            add("downloadSize", qsTr("Download size"), bytes(about.app.downloadSize))
            add("installedSize", qsTr("Installed size"), bytes(about.app.installedSize))
        }
        add("license", qsTr("Licence"), about.app.license)
        add("categories", qsTr("Categories"), (about.app.categories ?? []).map(c => GamePageText.categoryText(c)).filter(w => w !== "").slice(0, 3).join(", "))
        add("age", qsTr("Age rating"), about.hasRecord ? GamePageText.ageText(about.app.ageRating ?? "") : "")
        add("controller", qsTr("Controller"), about.hasRecord ? GamePageText.controllerText(about.app.controller ?? "none") : "")
        add("appId", qsTr("App ID"), about.appId)
        return out
    }
    readonly property string factKeys: facts.map(f => f.id).join("|")

    // The facts' rows, changed one by one: a fact that stays keeps its row and the focus; the focus of one that goes is on
    // its neighbour.
    ListModel { id: factModel }
    property int changes: 0
    function sync() {
        const keys = facts.map(f => f.id)
        let lost = -1
        for (let i = factModel.count - 1; i >= 0; --i) {
            if (keys.includes(factModel.get(i).key))
                continue
            if (repeater.itemAt(i)?.focus)
                lost = i
            factModel.remove(i)
        }
        for (let i = 0; i < keys.length; ++i) {
            let at = i
            while (at < factModel.count && factModel.get(at).key !== keys[i])
                ++at
            if (at === factModel.count)
                factModel.insert(i, { key: keys[i] })
            else if (at !== i)
                factModel.move(at, i, 1)
        }
        changes++
        const next = lost < 0 ? null : repeater.itemAt(Math.min(lost, factModel.count - 1))
        if (next)
            next.focus = true
    }
    onFactKeysChanged: sync()
    Component.onCompleted: sync()

    // Two columns while each has room for an app's ID beside its label.
    readonly property int columns: width >= 1300 * u ? 2 : 1 // token-ok: component-local, 04 §5.16 "Larger UI"

    // The rows of focus stops, as they stand.
    function stopRows() {
        const rows = []
        for (let i = 0; i < repeater.count; i += columns)
            rows.push(info.rows.slice(i, Math.min(i + columns, repeater.count)).filter(f => f))
        return rows
    }

    visible: facts.length > 0

    Grid {
        width: parent.width
        columns: info.columns
        columnSpacing: Theme.spaceM * info.u

        Repeater {
            id: repeater
            model: factModel

            delegate: SettingRow {
                id: fact
                required property string key
                required property int index
                readonly property var shown: info.facts.find(f => f.id === key) ?? ({})
                objectName: "fact_" + key
                width: (info.width - Theme.spaceM * info.u * (info.columns - 1)) / info.columns
                u: info.u
                kind: "info"
                ruleBelow: true
                label: shown.label ?? ""
                value: shown.value ?? ""
                onActiveFocusChanged: if (activeFocus) info.rowFocused(steamNote.visible && index === repeater.count - 1 ? steamNote : fact)
            }
        }
    }

    SettingRow {
        id: steamNote
        objectName: "detailSteamPlayTime"
        visible: info.about.isSteam
        width: parent.width
        u: info.u
        kind: "info"
        enabled: false
        label: qsTr("Play time for Steam games is not counted yet.")
    }
}
