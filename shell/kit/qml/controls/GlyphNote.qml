pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// A note under a setting row with button glyphs in its sentence (RUY-500, 04 §5): caption words and
// ButtonGlyphs, wrapped between words, never cut; a line is `glyphSize` high. `text` is one qsTr sentence
// with %1 and %2 (so a language can put the buttons where its grammar wants them); the note splits it
// there itself and draws a glyph in each gap. A glyph is an `action` ("accept") on the pad's `family`
// after `confirmMode`, or a button `position` ("south") on the family's pad. `sentence` is the full text
// with the glyphs' names, for the row's accessible value. It has the edges of a SettingNote, sits 4 u
// closer to its row than the row gap, and is a stop of its own as that one is (`stop`, 04 §5.20).
Item {
    id: note

    property real u: 1
    property bool stop: false
    // Its height without what `stop` adds: the pane decides by it.
    readonly property real naturalHeight: words.height
    property string text: ""
    property string family: ""
    property string confirmMode: "family"
    property string firstAction: ""
    property string firstPosition: ""
    property string secondAction: ""
    property string secondPosition: ""
    // The glyphs' objectNames (tests and the shots find them by these).
    property string firstName: "noteFirst"
    property string secondName: "noteSecond"

    readonly property string firstLabel: Glyphs.entryFor(firstAction, firstPosition, family, confirmMode).name
    readonly property string secondLabel: Glyphs.entryFor(secondAction, secondPosition, family, confirmMode).name
    readonly property string sentence: text.replace("%1", firstLabel).replace("%2", secondLabel)
    // The words and the two buttons, in the sentence's order.
    readonly property var parts: text.split(/(%1|%2)|\s+/).filter(part => part !== undefined && part !== "")
    readonly property alias glyphRow: words

    width: parent ? parent.width : 0
    height: visible ? words.height + (stop ? 2 * Theme.spaceXs * u : 0) : 0
    Accessible.role: Accessible.StaticText
    Accessible.name: sentence
    Accessible.focusable: stop

    NoteStop { u: note.u }

    Flow {
        id: words
        objectName: note.objectName + "Row"
        width: parent.width
        leftPadding: Theme.spaceL * note.u
        rightPadding: Theme.spaceL * note.u
        y: (note.stop ? Theme.spaceXs : -4) * note.u     // 4 u closer to its row than the row gap (04 §5)

        Repeater {
            model: note.parts
            Item {
                id: part
                required property string modelData
                required property int index
                readonly property bool isGlyph: modelData === "%1" || modelData === "%2"
                // `spaceXs` at a button. Between two words the space is part of the first one's text (a no-break one,
                // which counts in its width), so it is as wide as inside a line of text.
                readonly property string next: note.parts[index + 1] ?? ""
                readonly property bool spaced: !isGlyph && next !== "" && next !== "%1" && next !== "%2"
                readonly property real gap: next === "" || spaced ? 0 : Theme.spaceXs * note.u
                width: (isGlyph ? glyph.width : word.contentWidth) + gap
                height: Theme.glyphSize * note.u

                Text {
                    id: word
                    visible: !part.isGlyph
                    anchors.verticalCenter: parent.verticalCenter
                    text: part.isGlyph ? "" : part.modelData + (part.spaced ? "\u00a0" : "")
                    textFormat: Text.PlainText
                    color: Theme.text
                    font.pixelSize: Theme.typeCaption * note.u
                }
                ButtonGlyph {
                    id: glyph
                    readonly property bool second: part.modelData === "%2"
                    objectName: !part.isGlyph ? "" : second ? note.secondName : note.firstName
                    visible: part.isGlyph
                    anchors.verticalCenter: parent.verticalCenter
                    u: note.u
                    action: !part.isGlyph ? "" : second ? note.secondAction : note.firstAction
                    position: !part.isGlyph ? "" : second ? note.secondPosition : note.firstPosition
                    family: note.family
                    confirmMode: note.confirmMode
                }
            }
        }
    }
}
