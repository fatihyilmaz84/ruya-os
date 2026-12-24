import QtQuick
import RuyaShell

// The text bed of Home (04 §5.7 "Shade on the artwork", RUY-2218): the kit's TextBed at the words that stand on Home's
// artwork. Its top line stands a little over the hero's, as accented capitals rise out of the title's line box; its right end that of what the hero draws or of the current row's title, whichever is
// further. It moves with the column. Where the hero fades out in the rows, the bed goes down to the row's title, which
// stays.
TextBed {
    id: bed

    required property HomeColumn column
    required property HeroBlock hero
    // Home is still being read: no words yet.
    property bool blank: false

    // The right ends, as they are and as drawn: for another game the bed changes while the art fades.
    readonly property real heroEnd: blank ? 0 : hero.x + hero.drawn.width
    readonly property real rowEnd: column.currentRowItem ? column.currentRowItem.titlePill.x + column.currentRowItem.titlePill.width : 0
    property real drawnHeroEnd: heroEnd
    property real drawnRowEnd: rowEnd
    Behavior on drawnHeroEnd { NumberAnimation { duration: Theme.tintMs; easing.type: Easing.InOutQuad } }
    Behavior on drawnRowEnd { NumberAnimation { duration: Theme.tintMs; easing.type: Easing.InOutQuad } }

    // The top line with no hero: so far above the row's title that the bed is strong enough for body text on a focus fill.
    readonly property real rowLead: 134 * u // token-ok: component-local, 04 §5.7 (where the hero's buttons begin)

    // Its place with the column `lift` of the way up.
    function topAt(lift) {
        return column.slotAt(lift) - rowLead - (column.heroRoom + ThemeMath.homeArt.titleLead * u - rowLead) * column.heroOpacityAt(lift)
    }
    function rightAt(lift, heroEnd, rowEnd) {
        return rowEnd + Math.max(0, heroEnd - rowEnd) * column.heroOpacityAt(lift)
    }
    textTop: topAt(column.lift)
    textRight: rightAt(column.lift, drawnHeroEnd, drawnRowEnd)

    // Its place when nothing moves any more, for the top bar's light (TopBarLight): measured once, not on every frame.
    readonly property real settledTop: topAt(column.inRows ? 1 : 0)
    readonly property real settledRight: rightAt(column.inRows ? 1 : 0, heroEnd, rowEnd)
}
