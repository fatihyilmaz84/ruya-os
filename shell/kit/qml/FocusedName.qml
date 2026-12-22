import QtQuick
import RuyaKit

// The full name of the focused card (04 §5.13, RUY-2166): one line over the hint bar, for a page of cover cards, whose
// captions cut a long name where its region and revision stand. The band between the hint shade's top and the hint bar
// is free under every focused card at every UI size (RowGrid's `clearBottom`). A name that is wider than the page is
// cut before its brackets, which stay whole ("Harbour Lights Chron... (Europe) (Rev 1)");
// brackets that are wider than the page by themselves are cut in the middle, so the revision at their end stays.
//
// The host places it beside its HintBar and HintShade (children of one item), over both, and gives `fullName`: "" while
// no card has the focus.
TailText {
    id: line

    property string fullName: ""
    property HintBar hintBar: null
    property real u: 1
    property real marginX: 0

    // Where the brackets at the name's end start; the whole name when it has none, or nothing else.
    readonly property int tailAt: {
        const at = fullName.search(/\s*[(\[][^()\[\]]*[)\]](\s*[(\[][^()\[\]]*[)\]])*\s*$/)
        return at > 0 ? at : fullName.length
    }

    x: marginX
    y: hintBar ? hintBar.y - Theme.spaceS * u - height : 0
    width: maxWidth
    maxWidth: parent ? parent.width - 2 * marginX : -1
    elide: Text.ElideMiddle
    visible: fullName !== ""
    name: fullName.slice(0, tailAt)
    tail: fullName.slice(tailAt)
    color: Theme.text
    font.pixelSize: Theme.typeCaption * u
    font.weight: Theme.weightDemiBold
    lineHeightMode: Text.FixedHeight
    lineHeight: 30 * u // token-ok: component-local, 04 §5.9 (the caption's line box)
}
