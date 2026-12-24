import QtQuick
import RuyaShell

// The shade under Home's rows (04 §5.7 "Names on the artwork", RUY-2229): it comes with them, so the names below the cards read
// over any artwork, right of the text bed too. `background`, clear at the current row's title and from the names down as strong
// as they need; the picture above the row keeps its colours. Its place is the rows' own, up; only its opacity follows
// them, so nothing of it is laid out again on the way and nothing is drawn at rest. The strength is
// `ThemeMath.homeRowsShade`'s, which the contrast gate measures. It fills the artwork.
Item {
    id: shade

    required property HomeColumn column

    // The top of the names below the cards, with the rows up.
    readonly property real namesTop: column.rowsTop + column.rowHeight - column.nameHeight
    readonly property color solid: Qt.alpha(Theme.background, ThemeMath.homeRowsShade(Theme.artCaptionFade, namesTop / Math.max(1, height)))

    opacity: column.lift
    visible: opacity > 0

    Rectangle {
        objectName: "homeRowsShadeFill"
        y: shade.column.rowsTop
        width: parent.width
        height: Math.max(0, parent.height - y)
        gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.alpha(Theme.background, 0) }
            GradientStop { position: Math.min(1, (shade.namesTop - shade.column.rowsTop) / Math.max(1, shade.height - shade.column.rowsTop)); color: shade.solid }
            GradientStop { position: 1.0; color: shade.solid }
        }
    }
}
