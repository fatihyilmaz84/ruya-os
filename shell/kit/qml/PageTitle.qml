import QtQuick
import RuyaKit

// Page title (04 §2 "Pages", §5 "Page title", RUY-1552): a page's name, `typeDisplay` Light in `text`, plain text,
// placed where every page has it: at the safe area's left edge and `topOffset` (110 u) below the safe area's top
// (x 96, y 164 at 1080p). The owner gives its safe-area insets (`marginX`, `marginY`: the shell's Page its own, an
// app the ones it computes from ThemeSource.safeArea) and starts its content `spaceL` below the title. An owner that
// gives it a `width` (the room between the safe area's edges) gets a title that elides at the right edge (RUY-1706:
// a long system name in "Apps that play %1"); without a width it is as wide as its text.
Text {
    property real u: 1
    property real marginX: 0
    property real marginY: 0
    readonly property real topOffset: 110 * u // token-ok: component-local, 04 §2 "Pages" (title below the safe area's top)

    x: marginX
    y: marginY + topOffset
    textFormat: Text.PlainText
    elide: Text.ElideRight
    color: Theme.text
    font.pixelSize: Theme.typeDisplay * u
    font.weight: Theme.weightLight
}
