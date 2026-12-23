pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// A page's column of blocks that scrolls to the focused block (04 §5 "Glide column", RUY-1410; the game page's
// column, moved out of the shell's `AppDetailPage.qml`): a clipping viewport that fills its parent and a `Column` of
// the items declared inside it, `spaceXxl` apart. The owner says which block the column puts at the top of the
// view (`scrollTo`: usually the section whose heading it wants there), and the column glides there over `glideMs`
// (`easeGlide`; a cut under reduced motion), never past its own end.
//
//   scrollTo       a block of the column (a direct child): its top goes to `restAt`. null: the column's top, moved up by
//                  `topOffset`
//   restAt         how far under the viewport's top that is: 0, or for a view that is the whole screen the line where a
//                  heading may stand (04 §5.16). `passed(block)`, for a direct child: the block lies above that line; the page fades it out
//   focusStop      the item that has the focus, anywhere inside the column, or null. Only while `scrollTo` is set: the column
//                  stops where this item is whole between the resting line and `viewHeight` (a large UI size: a block is taller than the
//                  view); one that is taller than that room shows its top
//   topOffset      what the column is moved up by while `scrollTo` is null (a block on the first screen whose ring
//                  would be clipped at the foot: the shell's Your activity)
//   bleedSide      the viewport reaches this far past the content's left and right edges, and the column is inset by as
//                  much: focus rings and grown cards draw freely past the content, which stays where the page puts it
//   bleedTop       the viewport reaches this far above the page's content area (a column that has the whole screen)
//   bleedBottom    the viewport reaches this far below the room scrolling uses (`viewHeight`), under the hint bar's
//                  band, so content runs into the hint shade and fades instead of ending in a hard line
//   shadeBottom    how much of the page's own content area lies under the hint shade: scrolling keeps the column's end above
//                  it (`viewHeight` ends there). 0: the end may stand in the shade's clear part
//   offset, column and columnName are internal, for the console's own pages and the tests.
//   offset         how far the column is moved up now (the goal; `column.y` follows over `glideMs`)
//   viewHeight     the room scrolling uses: the viewport's height without `bleedBottom`
//   column         the Column (a test or an owner that needs its width or height)
//   columnName     its objectName
Item {
    id: scroller

    property real u: 1
    property Item scrollTo: null
    property Item focusStop: null
    property real topOffset: 0
    property real restAt: 0
    property real bleedSide: 0
    property real bleedTop: 0
    property real bleedBottom: 0
    property real shadeBottom: 0
    property alias columnName: column.objectName

    readonly property real viewHeight: height - bleedBottom - shadeBottom
    readonly property real offset: scrollTo ? Math.max(0, Math.min(withStop(scrollTo.y - restAt), column.height - viewHeight)) : topOffset
    readonly property alias column: column
    default property alias blocks: column.data

    function withStop(goal) {
        if (!focusStop)
            return goal
        // By the items' own `y`, not mapToItem: a binding follows those.
        let top = 0
        for (let item = focusStop; item && item !== column; item = item.parent)
            top += item.y
        const least = top + focusStop.height + Theme.spaceS * u - viewHeight
        return Math.min(Math.max(goal, least), top - restAt)
    }

    function passed(block) {
        return block.y + block.height - offset <= restAt
    }

    anchors {
        fill: parent
        topMargin: -scroller.bleedTop
        leftMargin: -scroller.bleedSide
        rightMargin: -scroller.bleedSide
        bottomMargin: -scroller.bleedBottom
    }
    clip: true

    Column {
        id: column
        x: scroller.bleedSide
        width: parent.width - 2 * scroller.bleedSide
        y: -scroller.offset
        spacing: Theme.spaceXxl * scroller.u
        Behavior on y {
            NumberAnimation { duration: Theme.glideMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide }
        }
    }
}
