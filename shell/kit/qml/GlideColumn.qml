pragma ComponentBehavior: Bound
import QtQuick
import QtQml.Models
import RuyaKit

// A page's column of blocks that scrolls to the focused block (04 §5 "Glide column", RUY-1410; the game page's
// column, moved out of the shell's `AppDetailPage.qml`): a clipping viewport that fills its parent and a `Column` of
// the items declared inside it, `spaceXxl` apart. The owner says which block the column puts at the top of the
// view (`scrollTo`: usually the section whose heading it wants there), and the column glides there over `glideMs`
// (`easeGlide`; a cut under reduced motion), never past its own end.
//
//   scrollTo       a block of the column (a direct child): its top goes to `restAt`. null: the column's top, moved up by
//                  `topOffset`
//   safeTop        for a view that is the whole screen: the safe area's top in it, else 0. Nothing is half cut there (04 §5.16):
//                  in a scrolled column a part that starts above it fades out over `glideMs`, and so does a block that lies above
//                  `restAt` as a whole. The parts are a block's `glideParts` (GlideBlock: its heading and each of its rows;
//                  GameHeader: its cover, words and buttons); a block without that list goes only as a whole. What holds
//                  `focusStop` never fades. The column owns the `opacity` of its blocks and their parts
//   restAt         how far under the viewport's top a block's heading rests: 0, or `spaceXxl` under `safeTop`.
//                  `passed(block)`, for a direct child: the block lies above that line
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
    property real safeTop: 0
    property real restAt: safeTop > 0 ? safeTop + Theme.spaceXxl * u : 0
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
        const top = topOf(focusStop)
        const least = top + focusStop.height + Theme.spaceS * u - viewHeight
        return Math.min(Math.max(goal, least), top - restAt)
    }

    // Where an item of the column starts in it. By the items' own `y`, not mapToItem: a binding follows those.
    function topOf(item) {
        let top = 0
        for (let at = item; at && at !== column; at = at.parent)
            top += at.y
        return top
    }

    function passed(block) {
        return block.y + block.height - offset <= restAt
    }

    // ---- what fades out at the top ----

    readonly property var parts: {
        const all = []
        for (const block of column.children)
            all.push(...partsOf(block))
        return all
    }
    function partsOf(block) {
        return [{ item: block, whole: true }].concat(Array.from(block.glideParts ?? []).filter(item => item).map(item => ({ item: item, whole: false })))
    }
    function holdsFocus(item) {
        for (let at = focusStop; at && at !== column; at = at.parent) {
            if (at === item)
                return true
        }
        return false
    }
    function gone(part) {
        if (offset <= 0 || !part.item || holdsFocus(part.item))
            return false
        return part.whole ? passed(part.item) : topOf(part.item) - offset < safeTop - 0.5
    }

    Instantiator {
        model: scroller.parts
        // An animation writes past a Behavior the part may have on its own opacity (a setting row's).
        delegate: NumberAnimation {
            id: fade
            required property var modelData
            readonly property real goal: scroller.gone(modelData) ? 0 : 1
            target: modelData.item
            property: "opacity"
            duration: Theme.glideMs
            onGoalChanged: {
                to = goal
                restart()
            }
            Component.onCompleted: modelData.item.opacity = goal
        }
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
