import QtQuick

// One tab of the Ruya Hub (02 §1.6, RUY-2033): its table of rows, with the texts, timers and answers they need, and the list
// that shows them (HubRowList: the descriptors are described there) and has the focus and the keys. It fills the Hub's region and
// exists while it is the tab on screen. What a row does outside the Hub is a signal of its tab; what the tab draws itself (an
// empty state) is a child of it.
//
// To add a tab: its key in HubTabs, a HubTab with its rows, and its component in QuickMenu (`tabComponents`).
FocusScope {
    id: tab

    // The unit of a row that the tab draws itself (a row with a `component`).
    property real u: 1
    // The Hub is open on this tab: what runs or toasts only then asks this.
    property bool active: false
    // The tab's name where it scrolls with the rows (04 §5.11 "Large UI sizes"), else "".
    property string heading: ""
    // How far the rows go on under the region there, into the panel's padding.
    property real overhang: 0
    // The focus is on the tab bar, not in the rows.
    property bool onBar: false
    // The row whose Options menu is open over the Hub ("" for none).
    property string optionsKey: ""
    property var rows: []
    // Optional: the row that stands under them and does not scroll (HubRowList.foot).
    property var foot: null
    // Optional, (key, at) => key: which row gets the focus when the row `key`, at place `at`, has gone. null: the row now there.
    property var focusAfter: null
    // Optional: the row the focus comes to when the player enters the rows, "" for the first one.
    property string firstKey: ""

    // The list: its rows' keys, where the focus stands in it, and what the buttons do there.
    readonly property alias list: list
    readonly property bool hasRows: list.itemKeys.length > 0
    readonly property alias currentKey: list.currentKey
    readonly property alias hints: list.hints

    // Up on the first row.
    signal upRequested()
    // A key was used in the rows; LB, RB and Back are the Hub's.
    signal keyUsed()

    focus: true

    HubRowList {
        id: list
        anchors.fill: parent
        focus: true
        u: tab.u
        rows: tab.rows
        foot: tab.foot
        focusAfter: tab.focusAfter
        firstKey: tab.firstKey
        heading: tab.heading
        overhang: tab.overhang
        onBar: tab.onBar
        anchoredKey: tab.optionsKey
        onUpRequested: tab.upRequested()
        onKeyUsed: tab.keyUsed()
    }
}
