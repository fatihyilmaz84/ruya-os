import QtQuick
import RuyaKit

// The full name of the focused card (04 §5.13, RUY-2166): one line over the hint bar, for a page of cover cards, whose
// captions cut a long name where its region and revision stand. The band between the hint shade's top and the hint bar
// is free under every focused card at every UI size (RowGrid's `clearBottom`). A name that is wider than the page is
// cut before its brackets, which stay whole ("Harbour Lights Chron… (Europe) (Rev 1)"; TailText).
//
// The console's own (not offered to apps). The host places it beside its HintBar and HintShade (children of one item), over
// both, and gives `fullName` (CoverGrid's `focusedName`): "" while no card has the focus. Without a hint bar it has no
// place and does not show.
Item {
    id: root

    property string fullName: ""
    property HintBar hintBar: null
    property real u: 1
    property real marginX: 0

    x: marginX
    y: hintBar ? hintBar.y - Theme.spaceS * u - height : 0
    width: parent ? parent.width - 2 * marginX : 0
    height: 30 * u // token-ok: component-local, 04 §5.9 (the caption's line box)
    visible: fullName !== "" && hintBar !== null

    onFullNameChanged: line.showName()
    Component.onCompleted: line.showName()

    TailText {
        id: line
        objectName: "focusedNameLine"

        // The brackets at the name's end are its tail, with the space before them; a name that has none, or nothing else, is
        // all name. Brackets may nest, and one that is never closed reaches to the end.
        function showName() {
            const full = root.fullName
            let at = -1
            let depth = 0
            for (let i = 0; i < full.length; ++i) {
                const c = full[i]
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
            const before = at < 0 ? 0 : full.slice(0, at).replace(/\s+$/, "").length
            const tailAt = before > 0 ? before : full.length
            show(full.slice(0, tailAt), full.slice(tailAt))
        }

        width: root.width
        maxWidth: root.width
        // At the left edge whatever the name's own direction is.
        horizontalAlignment: Text.AlignLeft
        color: Theme.text
        font.pixelSize: Theme.typeCaption * root.u
        font.weight: Theme.weightDemiBold
        lineHeightMode: Text.FixedHeight
        lineHeight: root.height
    }
}
