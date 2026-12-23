import QtQuick

// What the Play with picker (PlayWithPicker, 04 §5.6) lists and stores, whatever answers "which program or copy
// starts this game" (RUY-1684): a ROM game's apps (PlayWithState, Library1 PlayWith and SetPlayWith) or a game's
// installations (InstallationChoice, Library1 SetPreferredInstallation). The picker reads the rows and asks for a
// choice through this interface only, so one picker serves both and neither copies it.
//
// A source sets the properties as bindings and answers the two requests (the picker asks only while the source is not
// `busy`; a request while busy is ignored): every chooseRequested ends in exactly one
// `settled` or `refused` (possibly at once, while it is being emitted); a layerRequested ends in nothing or in a
// `refused`. A change of profile ends a request on its way in nothing.
QtObject {
    // The picker's rows, in order: [{ key, label, detail }].
    property var entries: []
    // The key of the row in use ("" none: nothing is stored and nothing is a default).
    property string currentKey: ""
    // What follows the game's title under the picker's title ("" none): a ROM game's system.
    property string systemName: ""
    // The choice has two layers, the signed-in profile's and all profiles' (the "Use for all profiles" toggle).
    property bool layered: false
    // A choice is stored for this game (its layer is the toggle's), and whether that layer is all profiles.
    property bool stored: false
    property bool storedAll: false
    // What the picker says when there is no row ("" none: it closes then): a label and its detail line.
    property string emptyLabel: ""
    property string emptyDetail: ""
    // A request is on its way: the picker asks nothing more until it ends.
    property bool busy: false

    // The picker's requests: choose the row `key` (in all profiles' layer when `all`, for a layered source), and
    // move the stored choice to the other layer.
    signal chooseRequested(string key, bool all)
    signal layerRequested(bool all)
    // A choice needs nothing more: `changed` when it was stored ("ok"), false when there was nothing to store.
    signal settled(bool changed)
    // A request was refused: nothing changed (what is stored is read again).
    signal refused()
}
