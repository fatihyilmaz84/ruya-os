import QtQuick

// What stands in the pill of a "custom" row of the Ruya Hub's list (HubRowList). The component's root reads its row here, from
// its first frame on: `(parent as HubRowContent)?.row`. A `bare` row draws what the pill would, from the row's state here.
Loader {
    property var row: null
    property bool focused: false
    property bool anchored: false
    property bool holdShown: false
    property real holdProgress: 0
}
