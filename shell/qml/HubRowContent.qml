import QtQuick

// What stands in the pill of a "custom" row of the Ruya Hub's list (HubRowList). The component's root reads its row here, from
// its first frame on: `(parent as HubRowContent)?.row`.
Loader {
    property var row: null
}
