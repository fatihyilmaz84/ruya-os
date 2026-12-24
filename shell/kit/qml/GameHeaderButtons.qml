pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// A game header's button row (04 §5 "Game header"): the primary ones first, `rowHeight` high, in an order and with widths that
// fit `room`. Internal, a part of GameHeader.
Item {
    id: row

    property real u: 1
    // [{key, text, primary, icon, dimmed, name}], as GameHeader takes them; `key` is required and unique.
    property var actions: []
    // Accept on a dimmed primary button says a reason that is not on the page (GameHeader's `unseenReason`).
    property bool answers: false
    // The width the row may take.
    property real room: 0

    signal actionAccepted(string key)
    signal actionBlocked(string key)
    signal actionFocused(Item item)

    readonly property var primaryActions: actions.filter(a => a.primary === true)
    readonly property var secondaryActions: actions.filter(a => a.primary !== true)
    // The Repeaters' models: a count and a key string do not change with a text or a dimmed state.
    readonly property int primaryCount: primaryActions.length
    readonly property string secondaryKeys: JSON.stringify(secondaryActions.map(a => a.key))

    // How the row fits its line: the buttons with a label are 280 u at least; where there is no room for that, all as wide as
    // they can be; where even their words are too long, they close up: gaps of `spaceS`, and sides from `spaceXl` down to
    // `spaceS`. `least` is the least width, `cut` what each gives up of its own.
    readonly property var fit: {
        const all = items()
        const labelled = all.filter(b => b.iconOnly !== true).map(b => b.implicitWidth).sort((a, b) => b - a)
        const left = gap => room - (all.length - 1) * gap * u - (all.length - labelled.length) * Theme.rowHeight * u
        const words = labelled.reduce((sum, w) => sum + w, 0)
        if (words > left(Theme.spaceM))
            return { gap: Theme.spaceS, least: 0,
                     cut: Math.max(0, Math.min((words - left(Theme.spaceS)) / labelled.length, 2 * (Theme.spaceXl - Theme.spaceS) * u)) }
        let rest = left(Theme.spaceM)
        let least = 0
        for (let i = 0; i < labelled.length && least === 0; ++i) {
            const share = rest / (labelled.length - i)
            if (labelled[i] <= share)
                least = Math.min(280 * u, Math.floor(share)) // token-ok: component-local, 04 §5 "Game header" (button minimum)
            rest -= labelled[i]
        }
        return { gap: Theme.spaceM, least: least, cut: 0 }
    }
    function buttonWidth(button) {
        return Math.max(fit.least, button.implicitWidth - fit.cut)
    }

    // The buttons, in focus order.
    function items() {
        const all = []
        for (let i = 0; i < primaryButtons.count; ++i)
            all.push(primaryButtons.itemAt(i))
        for (let i = 0; i < secondaryButtons.count; ++i)
            all.push(secondaryButtons.itemAt(i))
        return all.filter(b => b)
    }

    function secondaryAction(key) {
        return secondaryActions.find(a => a.key === key) ?? ({})
    }

    width: buttonRow.width
    height: Theme.rowHeight * u
    visible: actions.length > 0

    Row {
        id: buttonRow
        objectName: "gameHeaderButtonRow"
        spacing: row.fit.gap * row.u

        Repeater {
            id: primaryButtons
            model: row.primaryCount
            delegate: PrimaryButton {
                id: primary
                required property int index
                readonly property var action: row.primaryActions[index] ?? ({})
                objectName: action.name ?? ""
                width: row.buttonWidth(primary)
                height: Theme.rowHeight * row.u
                u: row.u
                text: action.text ?? ""
                dimmed: action.dimmed === true
                answers: dimmed && row.answers
                onAccepted: row.actionAccepted(action.key)
                onBlocked: row.actionBlocked(action.key)
                onActiveFocusChanged: if (activeFocus) row.actionFocused(primary)
            }
        }
        Repeater {
            id: secondaryButtons
            model: JSON.parse(row.secondaryKeys)
            delegate: SecondaryButton {
                id: secondary
                required property string modelData
                readonly property var action: row.secondaryAction(modelData)
                objectName: action.name ?? ""
                // An icon-only action is its circle, without the label buttons' widths.
                width: secondary.iconOnly ? implicitWidth : row.buttonWidth(secondary)
                height: Theme.rowHeight * row.u
                u: row.u
                text: action.text ?? ""
                iconName: action.icon ?? ""
                dimmed: action.dimmed === true
                onAccepted: row.actionAccepted(modelData)
                onBlocked: row.actionBlocked(modelData)
                onActiveFocusChanged: if (activeFocus) row.actionFocused(secondary)
            }
        }
    }
}
