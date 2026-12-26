import QtQuick
import RuyaKit

// What says that a game's files are not there (04 §5.18): it comes at once, and when they are back it goes with the short fade
// (`focusMs`; none with reduced motion). The one rule for a card's pill and line, the game page's header and Home's hero.
//
//   text       what says it now, "" for nothing
//   replaced   something else stands in its place: then it goes at once
//   drawn      what to draw: `text`, and while it leaves what that was
//   leaving    it is fading: draw it with the opacity `shown`
//   another()  the owner shows another item now: nothing of the last one fades
QtObject {
    id: fade

    property string text
    property bool replaced: false
    readonly property bool leaving: text === "" && !replaced && shown > 0
    readonly property string drawn: text !== "" ? text : leaving ? last : ""
    property real shown: 0
    property string last

    function another() {
        end()
        Qt.callLater(take)      // the new item's `text` may be the same words, or come only after this
    }
    function take() {
        if (text === "")
            return
        out.stop()
        last = text
        shown = 1
    }
    function end() {
        out.stop()
        last = ""
        shown = 0
    }

    onTextChanged: {
        if (text !== "")
            take()
        else if (replaced || last === "")
            end()
        else
            out.start()
    }
    onReplacedChanged: if (replaced && text === "") end()

    property NumberAnimation out: NumberAnimation { target: fade; property: "shown"; to: 0; duration: Theme.focusMs }
}
