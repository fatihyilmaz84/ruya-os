import QtQuick
import RuyaKit

// Leaving a list with rows chosen by hand asks first (04 §5.18, RUY-2344): the one rule of the pages that choose many
// (RomMovePage, RomNeedsPage), by B and by going to another tab. The page makes it its `guard` (RomPage), which the frame asks
// before it takes the page away. Nothing is asked with nothing chosen, or with what the row for all of them chose (one press
// chooses that again), nor where nothing can be done with a choice (a profile that is no admin). Rows chosen one by one ask,
// every one of them too.
//
//   list          the list whose rows are chosen; the page gives `detail`, which says how many (`said`) are let go
//   ask(leave)    false: the page may go now. True: the card is open, and `leave()` is called if the player leaves
RomConfirmDialog {
    id: card

    required property RomChoice list
    property var leave: null
    readonly property int count: list.chosenCount
    // The number the card speaks of: the last there was, so it stays while the card fades out.
    property int said: 0

    title: qsTr("Leave this list?")
    safeText: qsTr("Keep choosing")
    confirmText: qsTr("Leave", "Leaves the list; what was chosen there is let go")
    backText: safeText

    function ask(leaving) {
        if (!list.canAct || !list.byHand)
            return false
        leave = leaving
        said = count
        Sfx.open()
        open(Window.activeFocusItem)
        return true
    }

    // What it asks about ended while it was open.
    onCountChanged: {
        if (count > 0)
            said = count
        else if (shown)
            close()
    }

    onConfirmed: {
        list.clear()
        leave()
    }
}
