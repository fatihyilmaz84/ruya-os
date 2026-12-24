pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// What the buttons do right now (04 §5): one glyph and verb per action the screen on top accepts,
// bottom-left in the safe area. `hints` is a list of { action, text }, at most four, naming actions
// of 06 §11.1 (accept, back, options, ...), never letters (lint-glyph-actions.ps1); ButtonGlyph draws
// each on the active input (RUY-41). A hint with two actions and one verb (LB RB Sections) gives
// { actions: ["tabPrev", "tabNext"], text }; `actions: []` is a sentence with no glyph (the capture
// dialog on a pad); an optional `family` draws one device's glyph whatever
// the active input is (the capture dialog's Esc), and `confirmMode` with it (a page of one controller, Page.glyphFamily). Never focusable; the shell decides what it says
// and whether it shows.
Item {
    id: bar

    property var hints: []
    property real u: 1
    property bool shown: true
    // Over a game's picture: light words and discs on the dark HintShade, whatever the theme (04 §5.14).
    property bool dark: false

    readonly property int maxHints: 4

    implicitHeight: Theme.glyphSize * u
    implicitWidth: row.implicitWidth
    width: implicitWidth
    height: implicitHeight
    visible: shown && hints.length > 0
    activeFocusOnTab: false

    Row {
        id: row
        spacing: Theme.spaceL * bar.u

        Repeater {
            model: bar.hints.slice(0, bar.maxHints)

            delegate: Row {
                id: hint
                required property var modelData
                readonly property var actions: modelData.actions ?? [modelData.action]
                objectName: actions.length > 0 ? "hint_" + actions.join("_") : "hint_text"
                spacing: Theme.spaceS * bar.u

                readonly property string verb: modelData.text

                // Each glyph carries its own action and family, so no glyph reads the hint row while
                // the bar's model changes and the rows go.
                Repeater {
                    model: hint.actions.map(a => ({ action: a, family: hint.modelData.family ?? "",
                                                    confirmMode: hint.modelData.confirmMode ?? "" }))
                    delegate: ButtonGlyph {
                        required property var modelData
                        action: modelData.action
                        family: modelData.family !== "" ? modelData.family : InputSource.activeFamily
                        confirmMode: modelData.confirmMode !== "" ? modelData.confirmMode : InputSource.confirmButton
                        u: bar.u
                        color: bar.dark ? Theme.inkLight : Theme.primaryFill
                        ink: bar.dark ? Theme.hintShadeDark : Theme.onPrimary
                    }
                }
                Text {
                    objectName: "hintVerb"
                    anchors.verticalCenter: parent.verticalCenter
                    textFormat: Text.PlainText      // the verb can be an app's own word (a notification's action)
                    text: hint.verb
                    color: bar.dark ? Theme.inkLight : Theme.text
                    font.pixelSize: Theme.typeCaption * bar.u
                }
            }
        }
    }
}
