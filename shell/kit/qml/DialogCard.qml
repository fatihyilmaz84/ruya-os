import QtQuick
import RuyaKit

// Dialog card (04 §5 "Dialog card", RUY-1405): the modal dialog of the console and of an app. Fill the screen with it
// (or make it the root of a dialog); it draws the `scrim`, then a `panel` card, `radiusL`, with a `glassBorder`
// outline, centred, that is the content plus 60 u each side and `spaceXl` (48 u) above and below. The content (the
// default property) is a centred column `spaceL` apart: a title `typeTitle` DemiBold, an optional detail `typeBody`
// `textDim` at most `textMax` wide and wrapped, then the button row (`DialogButtonRow`). It is not a `GlassSheet`.
//
//   shown        the dialog's open state: it fades over `pageMs`, and is enabled only while shown
//   maxWidth     the card's widest, in design units (1300): the content keeps within `contentMax`, a detail within
//                `textMax` (1100 u)
//   fitToScreen  also caps the card, `contentMax` and `textMax` to the screen width minus `spaceXl` each side, and
//                to the safe area, so the texts wrap at a big UI size
//   modal        takes every key (shell/CLAUDE.md, modals); the owner still sees each press first in its own
//                `Keys.onPressed` (Back). false: a card inside a modal that takes the keys itself ("Who's playing?")
//   scrimShown, cardShown   hide the scrim, or the scrim and the card (a step of the dialog that shows something else,
//                such as a PIN pad in `above`)
//   placing      the card is centred in the band from the top safe-area edge down to the hint bar's band
//                (Theme.bandBottom, the bound the Options menu and TextSheet keep to) and, where it is taller (stacked
//                buttons at a big UI size), scaled down about its centre until it fits (1 whenever it already does), so it
//                never covers the hint bar. It declares `shadeOnBand`: a host with a HintShade ends the shade on
//                the band while the focus is in it (HintShade.rise 0; 04 §2 "Hint shade")
//   compact      less air, for a card with much text at the largest UI size (04 §5.18): 20 u between
//                the parts, 40 u each side and 32 u above and below; the owner makes its title `compactTitle`
//   above        items over the card, filling the dialog (a PIN pad that replaces it)
//   panel, column           the card and the content's column, for an owner that names or measures them
FocusScope {
    id: dialog

    property real u: 1
    property bool shown: false
    property real maxWidth: 1300 // token-ok: component-local, 04 §5 "Dialog card"
    property bool fitToScreen: false
    property bool modal: true
    readonly property bool shadeOnBand: true    // Theme.qml, "Hint shade"
    property bool scrimShown: true
    property bool cardShown: true
    property bool compact: false
    readonly property real compactTitle: 40     // token-ok: component-local, 04 §5.18 (the title's size of a compact card)
    readonly property real cardScale: Math.min(1, (bandBottom - bandTop) / (column.height + 2 * paddingY))
    readonly property real cardShift: (bandTop + bandBottom) / 2 - height / 2

    default property alias content: column.data
    property alias above: aboveLayer.data
    readonly property alias panel: panel
    readonly property alias column: column

    readonly property real paddingX: (compact ? 40 : 60) * u // token-ok: component-local, 04 §5 "Dialog card", 5.18
    readonly property real paddingY: (compact ? 32 : Theme.spaceXl) * u // token-ok: component-local, 04 §5.18
    // The screen's width the card may take: all of it, or (fitToScreen) the width minus `spaceXl` each side, never past
    // the safe area.
    readonly property real room: fitToScreen ? width - 2 * Math.max(Theme.spaceXl * u, Theme.safeArea * width) : Infinity
    // The widest the content may be, and a wrapped text in it (never under 200 u: a tiny window still shows a word).
    readonly property real contentMax: Math.max(200 * u, Math.min(maxWidth * u, room) - 2 * paddingX) // token-ok: component-local, 04 §5
    readonly property real textMax: Math.min(1100 * u, contentMax) // token-ok: component-local, 04 §5 "Dialog card"
    // The band the card stands in.
    readonly property real bandTop: Theme.bandTop(height)
    readonly property real bandBottom: Theme.bandBottom(height, u)

    visible: shown || opacity > 0       // from its first moment, when the fade is still at 0: Keys.forwardTo passes over what is not visible
    opacity: shown ? 1 : 0
    enabled: shown
    Behavior on opacity { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }

    Rectangle {
        objectName: "dialogScrim"
        anchors.fill: parent
        visible: dialog.scrimShown && dialog.cardShown
        color: Theme.scrim
    }

    Rectangle {
        id: panel
        anchors { horizontalCenter: parent.horizontalCenter; verticalCenter: parent.verticalCenter; verticalCenterOffset: dialog.cardShift }
        scale: dialog.cardScale
        visible: dialog.cardShown
        width: Math.min(column.width + 2 * dialog.paddingX, dialog.room)
        height: column.height + 2 * dialog.paddingY
        radius: Theme.radiusL * dialog.u
        color: Theme.panel
        border.width: Theme.hairlineAt(dialog.u)
        border.color: Theme.glassBorder
    }

    Column {
        id: column
        anchors { horizontalCenter: parent.horizontalCenter; verticalCenter: parent.verticalCenter; verticalCenterOffset: dialog.cardShift }
        scale: dialog.cardScale
        visible: dialog.cardShown
        spacing: (dialog.compact ? 20 : Theme.spaceL) * dialog.u // token-ok: component-local, 04 §5.18
    }

    Item {
        id: aboveLayer
        anchors.fill: parent
    }

    Keys.onPressed: event => {
        if (dialog.modal)
            event.accepted = true      // modal: nothing leaks to the page or the overlay underneath
    }
}
