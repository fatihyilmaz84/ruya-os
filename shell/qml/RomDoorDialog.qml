import QtQuick
import RuyaShell

// What the ROM door's Dialog cards (ManageConfirm, AccessCard, GameDriveCard) share with RomDoorHost (RUY-1770): the request the
// host hands the card, read from nothing else, and the members the host reads of every card. AccessPicker, a sheet
// and no Dialog card, declares the same members itself.
//
//   request     the request the host chose for the card ({} for none): a map of Platform.manageRequests or
//               Platform.accessRequests, the one thing of Platform's queues the card reads
//   requestId, seq, appId   its id ("" when none), its arrival number and the app that asked
//   appName     the app's name for the card's words (the host sets it when it shows the card)
//   modalHints  what the hint bar says while the card is up
DialogCard {
    property var request: ({})
    readonly property string requestId: request.request ?? ""
    readonly property real seq: request.seq ?? 0
    readonly property string appId: request.app ?? ""
    property string appName: ""

    property var modalHints: [{ action: "accept", text: qsTr("Select") }, { action: "back", text: qsTr("Cancel") }]
}
