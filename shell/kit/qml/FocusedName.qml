import QtQuick
import RuyaKit

// The full name of the focused card (04 §5.13, RUY-2166): one line over the hint bar, for a page of cover cards, whose
// captions cut a long name where its region and revision stand. The band between the hint shade's top and the hint bar
// is free under every focused card at every UI size (RowGrid's `clearBottom`). A name that is wider than the page is
// cut before its brackets, which stay whole ("Harbour Lights Chron… (Europe) (Rev 1)"; TailText).
//
// The console's own (not offered to apps). The host places it beside its HintBar and HintShade (children of one item), over
// both, and gives `fullName`: "" while no card has the focus. Without a hint bar it has no place and does not show.
TailText {
    id: line

    property string fullName: ""
    property HintBar hintBar: null
    property real u: 1
    property real marginX: 0

    // Where the brackets at the name's end start, with the space before them; the whole name when it has none, or nothing
    // else. Brackets may nest, and one that is never closed reaches to the end.
    readonly property int tailAt: {
        let at = -1
        let depth = 0
        for (let i = 0; i < fullName.length; ++i) {
            const c = fullName[i]
            if (c === "(" || c === "[") {
                if (depth === 0 && at < 0)
                    at = i
                ++depth
            } else if (depth > 0) {
                if (c === ")" || c === "]")
                    --depth
            } else if (c.trim() !== "") {
                at = -1
            }
        }
        const before = at < 0 ? 0 : fullName.slice(0, at).replace(/\s+$/, "").length
        return before > 0 ? before : fullName.length
    }

    x: marginX
    y: hintBar ? hintBar.y - Theme.spaceS * u - height : 0
    width: maxWidth
    maxWidth: parent ? parent.width - 2 * marginX : -1
    // At the left edge whatever the name's own direction is.
    horizontalAlignment: Text.AlignLeft
    visible: fullName !== "" && hintBar !== null
    name: fullName.slice(0, tailAt)
    tail: fullName.slice(tailAt)
    color: Theme.text
    font.pixelSize: Theme.typeCaption * u
    font.weight: Theme.weightDemiBold
    lineHeightMode: Text.FixedHeight
    lineHeight: 30 * u // token-ok: component-local, 04 §5.9 (the caption's line box)
}
