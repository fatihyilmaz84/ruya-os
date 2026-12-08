pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// A page's column of blocks that scrolls to the focused block (04 §5 "Glide column", RUY-1410; the game page's
// column, moved out of the shell's `AppDetailPage.qml`): a clipping viewport that fills its parent and a `Column` of
// the items declared inside it, `spaceXxl` apart. The owner says which block the column puts at the top of the
// view (`scrollTo`: usually the section whose heading it wants at y 258), and the column glides there over `glideMs`
// (`easeGlide`; a cut under reduced motion), never past its own end.
//
//   scrollTo       a block of the column (a direct child): its top goes to the viewport's top. null: the column's top,
//                  moved up by `topOffset`
//   topOffset      what the column is moved up by while `scrollTo` is null (a block on the first screen whose ring
//                  would be clipped at the foot: the shell's Your activity)
//   bleedSide      the viewport reaches this far past the content's left and right edges, and the column is inset by as
//                  much: focus rings and grown cards draw freely past the content, which stays where the page puts it
//   bleedBottom    the viewport reaches this far below the room scrolling uses (`viewHeight`), under the hint bar's
//                  band, so content runs into the hint shade and fades instead of ending in a hard line
//   offset         how far the column is moved up now (the goal; `column.y` follows over `glideMs`)
//   viewHeight     the room scrolling uses: the viewport's height without `bleedBottom`
//   column         the Column (a test or an owner that needs its width or height)
//   columnName     its objectName
Item {
    id: scroller

    property real u: 1
    property Item scrollTo: null
    property real topOffset: 0
    property real bleedSide: 0
    property real bleedBottom: 0
    property alias columnName: column.objectName

    readonly property real viewHeight: height - bleedBottom
    readonly property real offset: scrollTo ? Math.max(0, Math.min(scrollTo.y, column.height - viewHeight)) : topOffset
    readonly property alias column: column
    default property alias blocks: column.data

    anchors {
        fill: parent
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
