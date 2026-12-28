import QtQuick
import RuyaShell

// The head of a page about one pad's controls in games (Controls in games, Remap buttons, a stick; RUY-465): the pad is
// that of params { id } ("": the first connected one), and the hint bar draws its buttons (RUY-41). Rows reach the band.
Page {
    shadeOnBand: true

    readonly property string padId: String((params ?? {}).id ?? "")
    readonly property var pad: GameControls.padFor(padId)
    readonly property string family: pad ? pad.family : ""
    glyphFamily: family
    glyphConfirmMode: String(Input.confirmButtons[padId] ?? "family")
}
