import QtQuick
import RuyaKit

// Leaving a list with rows chosen by hand asks first (04 §5.18, RUY-2344): the one rule of the pages that choose many
// (RomMovePage, RomNeedsPage), by B and by going to another tab. The page makes it its `guard` (RomPage), which the frame asks
// before it takes the page away. Nothing is asked with nothing chosen, or with every row chosen (the row for all of them
// chooses that again with one press), nor where nothing can be done with a choice (a profile that is no admin).
//
//   list          the list whose rows are chosen; the page gives `detail`, which says how many are let go
//   ask(leave)    false: the page may go now. True: the card is open, and `leave()` is called if the player leaves
RomConfirmDialog {
    id: card

    required property RomChoice list
    property var leave: null
    readonly property int count: list.chosenCount

    title: qsTr("Leave this list?")
    safeText: qsTr("Keep choosing")
    confirmText: qsTr("Leave", "Leaves the list; what was chosen there is let go")

    function ask(leaving) {
        if (!list.canAct || list.isChosen(0))
            return false
        leave = leaving
        Sfx.open()
        open(Window.activeFocusItem)
        return true
    }

    // What it asks about ended while it was open.
    onCountChanged: {
        if (shown && count === 0)
            close()
    }

    onConfirmed: {
        list.clear()
        leave()
    }
}
