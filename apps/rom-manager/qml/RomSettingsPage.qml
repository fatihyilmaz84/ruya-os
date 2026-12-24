pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// The Settings tab (04 §5.6 "Settings", RUY-1412, RM-4): the artwork switch, Delete downloaded artwork, the storage
// figures and the credits, in the kit's SettingsPane (a column 1100 u wide from the content area's top left).
//
//   switch     "Download artwork and game info", the first stop. A flips it at once and asks the door (RomSettings
//              keeps the state: optimistic, sprung back when the door refuses, one call at a time); a refusal is the
//              caption under the switch, never a toast. A held A flips it once.
//   delete     "Delete downloaded artwork" (RUY-1842): live until a refusal says this profile is no admin. A opens the
//              confirm card (RomConfirmDialog: Cancel, focused, and Delete; Back is Cancel); Delete asks the door once
//              (DeleteArtwork, console-wide) and the row's value is the outcome: "Deleting…", "Deleted", "Admin only" or
//              "Could not delete". The door answers "ok" the same whether or not an entry had art, so it says no
//              more. Once SetSetting or DeleteArtwork has refused this profile the row is dimmed with "Admin only": A
//              plays the error cue and opens nothing.
//   remove     "Remove all files that need a system" (RUY-1907, ADR-048 A20 point 8), shown while some entry needs a system
//              and after a removal until the tab is opened again. A asks Delete for them (RomSettings.removeNeedsSystem):
//              the shell draws the confirm card over the app (the count, every profile, the drive keeps its copies), the
//              app none. The row's value is the outcome: "Removing…", "Removed", "Admin only" (a refusal: dimmed from then
//              on, the error cue, no card) or "Could not remove"; the player saying no is no outcome. It sits with the other
//              admin action; the page of these files (RomNeedsPage) deletes chosen ones.
//   storage    fact rows from ListLocations' `internal` record, "–" while it has not answered: Games (the entries that have
//              a system), Needs a system (only while some do), Space used, Free space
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
    // What A does in the pane: Change, while the pane has the focus and its hints (the focused row's own, by kind: a fact
    // says no A) have one. The dimmed delete row loses it in the frame's resolver (ControlState.resolveHints), not here.
    readyHints: artworkDialog.shown ? artworkDialog.modalHints
        : pane.activeFocus && pane.hints.some(h => h.action === "accept") ? [{ action: "accept", text: qsTr("Change") }] : []
    modal: artworkDialog.shown

    // The column's width (04 §5.6 "Settings": 1100 u at 1080p).
    readonly property real columnWidth: 1100 * u     // token-ok: component-local, 04 §5.6 "Settings"
    // The storage figure of a record that is missing.
    readonly property string noFigure: "–"
    // The delete row's value: what the last DeleteArtwork did, "" while the row has nothing to say.
    readonly property string deleteValue: {
        if (settings.notAdmin)
            return qsTr("Admin only")
        if (settings.deleting)
            return qsTr("Deleting…")
        if (settings.deleteResult === "")
            return ""
        return settings.deleteResult === "ok" ? qsTr("Deleted") : qsTr("Could not delete")
    }
    // The remove row's value: what the last removal did, "" while the row has nothing to say (the player's no is none).
    readonly property string removeValue: {
        if (settings.notAdmin)
            return qsTr("Admin only")
        if (settings.removing)
            return qsTr("Removing…")
        if (settings.removeResult === "" || settings.removeResult === "cancelled")
            return ""
        return settings.removeResult === "ok" ? qsTr("Removed") : qsTr("Could not remove")
    }
    // What a refusal of SetSetting says (04 §5.6: a status the player cannot act on is one sentence).
    readonly property string problemText: settings.problem === "" ? "" : qsTr("Could not change this. Try again.")

    // A figure written for the UI language. It passes through qsTr so the binding runs again when the language
    // changes (Format is not reactive; the frame's library size does the same).
    function figureText(key) {
        const record = settings.internal
        if (!record)
            return noFigure
        return key === "entries" ? countText(record[key]) : writtenText(Format.bytes(record[key]))
    }
    function countText(count) {
        return writtenText(Number(count).toLocaleString(Qt.locale(), "f", 0))
    }
    function writtenText(written) {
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
        // The remove row and the Needs a system line come and go with the pile.
        function onInternalChanged() { Qt.callLater(page.relayoutPane) }
        function onRemoveResultChanged() { Qt.callLater(page.relayoutPane) }
    }

    // The tab opens on what the door holds now, and the figures follow the collection while it is open.
    Component.onCompleted: {
        settings.shownBy = page
        settings.reload()
        Qt.callLater(relayoutPane)
    }
    Component.onDestruction: {
        if (settings && settings.shownBy === page)      // the app's object may be gone first when the whole app is torn down
            settings.shownBy = null
    }

    SettingsPane {
        id: pane
        objectName: "settingsPane"
        width: Math.min(page.columnWidth, parent.width)
        height: parent.height
        u: page.u
        exitSound: false            // Back at a tab root is silent (04 §5.6): nothing is left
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
            dimmed: page.settings.notAdmin || page.settings.deleting
            label: qsTr("Delete downloaded artwork")
            value: page.deleteValue
            // A dimmed row says no with the error cue (the hint bar names no A); a live one asks first.
            onActivated: {
                if (dimmed)
                    Sfx.error()
                else
                    artworkDialog.open(deleteRow)
            }
        }

        SettingRow {
            id: removeRow
            objectName: "removeNeedsSystemRow"
            kind: "item"
            u: page.u
            visible: page.settings.needsSystem > 0 || page.settings.removeResult !== ""
            dimmed: page.settings.notAdmin || page.settings.removing
            label: qsTr("Remove all files that need a system")
            value: page.removeValue
            // A dimmed row says no with the error cue; a live one asks Delete, and the shell asks the player.
            onActivated: {
                if (dimmed)
                    Sfx.error()
                else
                    page.settings.removeNeedsSystem()
            }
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
        // The files the import could not place (A11.6): a line of their own, none while there are none (A20 point 8).
        SettingRow {
            objectName: "storageNeedsSystem"
            kind: "info"
            u: page.u
            visible: page.settings.needsSystem > 0
            label: qsTr("Needs a system")
            value: page.countText(page.settings.needsSystem)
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

    // The question before DeleteArtwork asks anything (04 §5.6 "Settings"): Cancel is the focused, safe answer.
    RomConfirmDialog {
        id: artworkDialog
        objectName: "artworkDialog"
        parent: page.overlay ?? page
        anchors.fill: parent
        u: page.u
        title: qsTr("Delete downloaded artwork?")
        detail: qsTr("The pictures are removed from this console. Your games are not touched.")
        safeText: qsTr("Cancel")
        confirmText: qsTr("Delete")
        danger: true
        backText: qsTr("Cancel")
        titleItem.objectName: "artworkDialogTitle"
        detailItem.objectName: "artworkDialogDetail"
        safeButton.objectName: "artworkCancel"
        confirmButton.objectName: "artworkDelete"
        onConfirmed: page.settings.deleteArtwork()
    }
}
