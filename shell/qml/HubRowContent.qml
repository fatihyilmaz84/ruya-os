import QtQuick

// Where a row of the Ruya Hub's list draws its own component (a "custom" row, HubRowList). The component's root reads its place
// here, from its first frame on: `(parent as HubRowContent)?.focused`.
Loader {
    property bool focused: false        // the list has the focus and stands on this row
}
