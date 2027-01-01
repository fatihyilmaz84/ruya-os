pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// Dialog button row (04 §5 "Dialog buttons", RUY-2534): the pills of a `DialogCard`'s question, the safe one first. They
// stand side by side, `spaceM` apart, while every one of them shows its words whole, else under each other at
// `fullWidth`, `spaceS` apart, in the same order. It is the one rule of every dialog: a card puts its `DialogButton`s
// (or a `PrimaryButton`) in it and neither sizes them nor moves the focus between them.
//
//   fullWidth   pixels: the card's room for the row (`contentMax`, or the card's own content width)
//   above       where Up goes from the row (from the top pill when stacked), for a card with a control over it
//   locked      the focus stays on the pill it is on (the card's action runs)
//   stacked     whether they stand under each other
//
// Left/Right (side by side) or Up/Down (stacked) move one pill and stop at the ends, with the navigate sound. A key the
// row does not use goes on to the card.
Grid {
    id: row

    property real u: 1
    required property real fullWidth
    property Item above: null
    property bool locked: false

    // The pills in order: every child but a Repeater that makes them. It changes with the children alone, so the
    // widths' bindings below are made once.
    readonly property var pills: {
        const list = []
        for (let i = 0; i < children.length; ++i) {
            if (!(children[i] instanceof Repeater))
                list.push(children[i])
        }
        return list
    }
    readonly property var shown: pills.filter(pill => pill.visible)
    readonly property bool stacked: shown.reduce((sum, pill) => sum + pill.implicitWidth, 0)
                                    + Theme.spaceM * u * Math.max(0, shown.length - 1) > fullWidth

    anchors.horizontalCenter: parent.horizontalCenter
    columns: stacked ? 1 : Math.max(1, shown.length)      // no empty column: it would keep its spacing
    columnSpacing: Theme.spaceM * u
    rowSpacing: Theme.spaceS * u

    Instantiator {
        model: row.pills
        delegate: Binding {
            required property Item modelData
            target: modelData
            property: "width"
            value: row.stacked ? row.fullWidth : modelData.implicitWidth
            restoreMode: Binding.RestoreNone    // a button that goes keeps nothing to restore
        }
    }

    Keys.onPressed: event => {
        const at = row.shown.findIndex(pill => pill.activeFocus)
        if (at < 0 || row.locked)
            return
        const by = row.stacked ? (event.key === Qt.Key_Down) - (event.key === Qt.Key_Up)
                               : (event.key === Qt.Key_Right) - (event.key === Qt.Key_Left)
        let to = by !== 0 ? row.shown[at + by] : undefined
        if (!to && event.key === Qt.Key_Up && (!row.stacked || at === 0))
            to = row.above
        if (!to)
            return
        Sfx.navigate()
        to.forceActiveFocus()
        event.accepted = true
    }
}
