import QtQuick
import RuyaShell

// Which installation of a game Play uses (RUY-137, RUY-1684; 04 §5.6), as the Play with picker's source
// (PlayWithSource): the rows are the game's installations in Library1's order, read from `Library.items` (no call of
// its own), the preferred one in use. A choice is Library1 SetPreferredInstallation for the signed-in profile only:
// the call has no all-profiles layer, so there is no "Use for all profiles" toggle (and no Store row: the page sets
// no `storeSystem`). The list follows ItemsChanged, which the service sends after a stored choice.
PlayWithSource {
    id: choice

    // The game (a Library item id).
    property string itemId
    readonly property var installations: (Library.items.find(i => i.id === choice.itemId) ?? {}).installations ?? []

    entries: installations.map(i => ({ key: i.id, label: InstallationText.label(i), detail: qsTr("Installed copy") }))
    currentKey: (InstallationText.preferredOf(installations) ?? {}).id ?? ""

    // The installation asked for, while SetPreferredInstallation is on its way ("" none).
    property string asked: ""
    busy: asked !== ""

    onChooseRequested: key => {
        if (busy)
            return
        if (key === currentKey) {
            settled(false)                           // Play uses it already
            return
        }
        asked = key
        Library.setPreferredInstallation(itemId, key)
    }

    readonly property Connections replies: Connections {
        target: Library
        // The answer names the call, not the game: the one on its way is ours.
        function onInstallationCallFinished(call, status) {
            if (call !== "SetPreferredInstallation" || choice.asked === "")
                return
            choice.asked = ""
            if (status === "ok")
                choice.settled(true)
            else
                choice.refused()
        }
    }
}
