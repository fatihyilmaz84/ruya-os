import QtQuick
import RuyaKit

// Where the rows of a menu's sheet stand (04 §5 "Options menu", §5.14), in pixels from the first row's top: MenuRows
// `spaceXs` apart. A row with `divider: true` has a hairline above it, with `spaceXs` on both sides in place of the gap.
QtObject {
    id: places

    property var rows: []            // [{ divider, ... }]
    property real u: 1

    readonly property real rowHeight: Theme.buttonHeight * u
    readonly property real gap: Theme.spaceXs * u
    // What a divider adds to the gap before its row, which becomes `2 x spaceXs + hairline` (9 u). Computed, never written as 9.
    readonly property real dividerDelta: gap + Theme.hairlineAt(u)
    readonly property var tops: {
        const tops = []
        let y = 0
        for (let i = 0; i < rows.length; ++i) {
            if (i > 0)
                y += rowHeight + gap + (rows[i].divider ? dividerDelta : 0)
            tops.push(y)
        }
        return tops
    }
    readonly property real height: tops.length > 0 ? tops[tops.length - 1] + rowHeight : 0 // lint-ok: not an Item (a QtObject)

    // The hairline above row `index`.
    function dividerY(index) {
        return (tops[index] ?? 0) - gap - Theme.hairlineAt(u)
    }
}
