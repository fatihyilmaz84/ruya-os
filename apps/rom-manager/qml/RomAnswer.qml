import QtQuick
import RuyaPlatform

// One of the door's answers about which app plays (ADR-048 A31): DefaultApp of a system (the system page's row) or HasApp of
// a game (the game page's Play), read by `ask`, which makes the call and returns its number. One call each time the owner
// comes to the front (`shown` turning true; none while one is open) and one for each `reload()` of the owner: after the
// request that may have changed the answer. Never polled, never one per card.
//
//   answer   the last answer: `status` ("" until the first, then the door's word) and its values by name, {hasApp} or
//            {name, chosen, installed}, which say something only for "ok". One property, replaced whole: whoever reads it
//            never sees the status of one answer with the values of another
//
// A read on its way keeps the last answer. Only the newest call counts (RomLibrary's rule): door call numbers are one
// sequence, so the number alone tells whose reply it is.
QtObject {
    id: reader

    property var ask
    property bool shown: false
    property var answer: ({ status: "" })
    // The newest call, 0 while none is open.
    property int call: 0

    function reload() {
        call = ask()
    }

    function take(reply, values) {
        if (reply !== call)
            return
        call = 0
        answer = values
    }

    onShownChanged: {
        if (shown && call === 0)
            reload()
    }
    Component.onCompleted: {
        if (shown && call === 0)
            reload()
    }

    property Connections door: Connections {
        target: RomsManage

        function onHasAppFinished(reply, status, hasApp) {
            reader.take(reply, { status: status, hasApp: hasApp })
        }

        function onDefaultAppFinished(reply, status, name, chosen, installed) {
            reader.take(reply, { status: status, name: name, chosen: chosen, installed: installed })
        }
    }
}
