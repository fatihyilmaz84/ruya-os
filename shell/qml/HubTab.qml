import QtQuick

// One tab of the Ruya Hub (02 §1.6, RUY-2033): its table of rows, with the texts, timers and answers they need. A tab draws
// nothing itself: HubRowList shows `rows` (the descriptors are described there) and has the focus and the keys. What a row does
// outside the Hub is a signal of its tab. The Hub of today shows these tables in its one list: the Quick Hub's rows are
// HubAppsTab's, a panel's are its tab's.
Item {
    // The unit of a row that the tab draws itself (a row with a `component`).
    property real u: 1
    // The Hub is open on this tab: what runs or toasts only then asks this.
    property bool active: false
    // The heading over the rows.
    property string title: ""
    property var rows: []
    // Optional, (key, at) => key: which row gets the focus when the row `key`, at place `at`, has gone. null: the row now there.
    property var focusAfter: null

    // The service answered a choice row (`async`); HubRowList.answerChoice.
    signal choiceAnswered(string key, var id, string status)
    // What a choice row offers, or has chosen, changed; HubRowList.settleChoices.
    signal choicesRefreshed()

    visible: false
}
