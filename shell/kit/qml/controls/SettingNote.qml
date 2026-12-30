import QtQuick
import RuyaKit

// The note under a setting row (RUY-590, 04 §5 "Note under a row"): one explanatory sentence in `text`,
// `typeCaption`, wrapped `spaceL` in from the row at both sides. `text` colour, not `textDim`: the
// note lies on the pane's glass, where `textDim` is too faint (04 §3.1). Visibility is the pane's.
// It is not focusable, but where it and its row do not fit into the pane together (`stop`, set by the
// pane, 04 §5.20): then it is a stop of its own, with the row focus.
Text {
    id: note

    property real u: 1
    property bool stop: false
    // Its height without what `stop` adds: the pane decides by it.
    readonly property real naturalHeight: contentHeight

    width: parent ? parent.width : 0
    leftPadding: Theme.spaceL * u
    rightPadding: Theme.spaceL * u
    topPadding: stop ? Theme.spaceXs * u : 0
    bottomPadding: stop ? Theme.spaceXs * u : 0
    color: Theme.text
    font.pixelSize: Theme.typeCaption * u
    wrapMode: Text.Wrap
    Accessible.focusable: stop

    NoteStop { u: note.u }
}
