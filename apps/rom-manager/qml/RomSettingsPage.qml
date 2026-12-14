pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// The Settings tab (04 §5.6 "Settings", RUY-1412, RM-4): the artwork switch, Delete downloaded artwork, the storage
// figures and the credits, in the kit's SettingsPane (a column 1100 u wide from the content area's top left).
//
//   switch     "Download artwork and game info", the first stop. A flips it at once and asks the door (RomSettings
//              keeps the state: optimistic, sprung back when the door refuses, one call at a time); a refusal is the
//              caption under the switch, never a toast. A held A flips it once.
//   delete     "Delete downloaded artwork": dimmed, still a stop, until the door serves DeleteArtwork (RUY-1418); its
//              value says why ("Not available yet", "Admin only" once SetSetting has refused this profile). A plays
//              the error cue and does nothing else.
//   storage    three fact rows from ListLocations' `internal` record, "–" while it has not answered
//   credits    the libretro attribution
//
// Up from the switch (the first row) goes to the tab pill: the pane takes every Up itself, so the row hands it to the
// frame (`leaveRequested`).
RomPage {
    id: page

    required property RomSettings settings

    title: qsTr("Settings")
    firstStop: artworkRow
    // The tab has its own doors (GetSettings, ListLocations, SetSetting): a ListSystems that fails, or a library with no
    // game, does not cover it (RUY-1588). Only a profile the app refuses gets the panel.
    condition: library.problem === "not-allowed" ? "not-allowed" : "ready"
    // What A does on a row of the pane: Change, while the focused row says A does something (its own `hints`, by kind: the
    // facts say nothing). The dimmed delete row loses it in the frame's resolver (ControlState.resolveHints), not here.
    readyHints: pane.focusedRow && pane.focusedRow.hints.some(h => h.action === "accept") ? [{ action: "accept", text: qsTr("Change") }] : []

    // The column's width (04 §5.6 "Settings": 1100 u at 1080p).
    readonly property real columnWidth: 1100 * u     // token-ok: component-local, 04 §5.6 "Settings"
    // The storage figure of a record that is missing.
    readonly property string noFigure: "–"
    // What a refusal of SetSetting says (04 §5.6: a status the player cannot act on is one sentence).
    readonly property string problemText: settings.problem === "" ? "" : qsTr("Could not change this. Try again.")

    // A figure written for the UI language. It passes through qsTr so the binding runs again when the language
    // changes (Format is not reactive; the frame's library size does the same).
    function figureText(key) {
        const record = settings.internal
        if (!record)
            return noFigure
        const written = key === "entries" ? Number(record.entries).toLocaleString(Qt.locale(), "f", 0) : Format.bytes(record[key])
        return qsTr("%1", "A storage figure, a count or a size, already written for the language").arg(written)
    }

    // The notes and the caption come and go in the pane's column: lay it out again at once. A real window can keep a
    // column filled late unlaid, with the view one row high (SettingsPane.reflow; offscreen it does not show).
    // `reflows` counts the calls, for the test.
    property int reflows: 0
    function relayoutPane() {
        reflows++
        pane.reflow()
    }
    Connections {
        target: page.settings
        function onArtworkChanged() { Qt.callLater(page.relayoutPane) }
        function onProblemChanged() { Qt.callLater(page.relayoutPane) }
    }

    // The tab opens on what the door holds now, and the figures follow the collection while it is open.
    Component.onCompleted: {
        settings.shown = true
        settings.reload()
        Qt.callLater(relayoutPane)
    }
    Component.onDestruction: {
        if (settings)           // the app's object may be gone first when the whole app is torn down
            settings.shown = false
    }

    SettingsPane {
        id: pane
        objectName: "settingsPane"
        width: Math.min(page.columnWidth, parent.width)
        height: parent.height
        u: page.u
        onExitRequested: {}         // Back at a tab root does nothing (the frame's rule)

        ToggleRow {
            id: artworkRow
            objectName: "artworkRow"
            u: page.u
            label: qsTr("Download artwork and game info")
            Keys.onUpPressed: page.leaveRequested()
            onToggled: value => {
                page.settings.setArtwork(value)
                checked = page.settings.artwork         // the switch shows the state, also when the press was ignored
            }
        }
        // The switch follows the object (a spring-back, a read); the row's own flip breaks a plain binding.
        Binding {
            target: artworkRow
            property: "checked"
            value: page.settings.artwork
        }
        SettingNote {
            objectName: "artworkNote"
            u: page.u
            leftPadding: Theme.spaceL * page.u
            rightPadding: Theme.spaceL * page.u
            text: qsTr("Artwork is looked up online by game name. Your files never leave the console.")
        }
        SettingNote {
            objectName: "artworkOffNote"
            u: page.u
            leftPadding: Theme.spaceL * page.u
            rightPadding: Theme.spaceL * page.u
            visible: !page.settings.artwork
            text: qsTr("With this off, games are not matched to names, regions or art.")
        }
        SettingNote {
            objectName: "artworkProblem"
            u: page.u
            leftPadding: Theme.spaceL * page.u
            rightPadding: Theme.spaceL * page.u
            visible: page.problemText !== ""
            color: Theme.errorText
            text: page.problemText
        }

        SettingRow {
            id: deleteRow
            objectName: "deleteArtworkRow"
            kind: "item"
            u: page.u
            dimmed: true            // until DeleteArtwork is served (RUY-1418)
            label: qsTr("Delete downloaded artwork")
            value: page.settings.notAdmin ? qsTr("Admin only") : qsTr("Not available yet")
            onActivated: Sfx.error()
        }

        GroupLabel {
            objectName: "storageLabel"
            u: page.u
            text: qsTr("Storage")
        }
        SettingRow {
            objectName: "storageGames"
            kind: "info"
            u: page.u
            label: qsTr("Games")
            value: page.figureText("entries")
        }
        SettingRow {
            objectName: "storageUsed"
            kind: "info"
            u: page.u
            label: qsTr("Space used")
            value: page.figureText("bytes")
        }
        SettingRow {
            objectName: "storageFree"
            kind: "info"
            u: page.u
            label: qsTr("Free space")
            value: page.figureText("free")
        }

        GroupLabel {
            objectName: "creditsLabel"
            u: page.u
            text: qsTr("Credits")
        }
        SettingNote {
            objectName: "creditsNote"
            u: page.u
            leftPadding: Theme.spaceL * page.u
            rightPadding: Theme.spaceL * page.u
            text: qsTr("Game names and regions come from the libretro database (CC BY-SA 4.0).")
        }
    }
}
