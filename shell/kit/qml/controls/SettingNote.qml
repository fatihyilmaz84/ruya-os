import QtQuick
import RuyaKit

// The note under a setting row (RUY-590, 04 §5 "Note under a row"): one explanatory sentence in `text`,
// `typeCaption`, wrapped at the pane column's width, never focusable. `text` colour, not `textDim`: the
// note lies on the pane's glass, where `textDim` is too faint (04 §3.1). Visibility is the pane's.
// `alert`: it says what went wrong. It is in `errorText`, the pane never dims it as its scroll cue, and a screen reader
// says it when it arrives (set its text before it shows).
Text {
    property real u: 1
    property bool alert: false
    readonly property string news: alert && visible ? text : ""
    onNewsChanged: {
        if (news !== "")
            Accessible.announce(news, Accessible.Assertive)
    }

    width: parent ? parent.width : 0
    color: alert ? Theme.errorText : Theme.text
    font.pixelSize: Theme.typeCaption * u
    wrapMode: Text.Wrap
}
