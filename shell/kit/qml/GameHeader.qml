pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// Game header (04 §5 "Game header", RUY-1552): the top block of a game page, moved out of the shell's game page
// (AppDetailPage.qml). A left column 960 u wide: the badges (36 u high, `spaceXs` apart), the line `typeBody`
// (`spaceS` above), the summary `typeBody` (two lines at most, 40 u apart, `spaceS` above), the buttons (`rowHeight`,
// at least 280 u wide, `spaceM` apart, 32 u above), then the status lines `typeCaption` (`spaceS` above the first,
// `spaceXs` apart). The art (`AppArt`, 704 x 396, `radiusM`) sits at the header's right edge; the header is as high
// as the art or the column, whichever is higher.
//
//   badges    [{ text, kind, name, shown, properName }]: one `Badge` each, in order; `kind` and `properName` as Badge's,
//             `name` its objectName, `shown` false hides it (the entry keeps its badge, so a binding can flip it). The row hides when no
//             badge shows.
//   line      the line under the badges ("" hides it): who made it, or what it is ("PlayStation · 2 discs")
//   summary   up to two lines ("" hides it)
//   actions   [{ key, text, primary, dimmed, name, icon }]: the buttons. The primary ones (`PrimaryButton`) come first, then
//             the others (`SecondaryButton`), each group in its order. A secondary action with an `icon` (a glyph name)
//             is the icon-only button (04 §5.6 "Gear button": the circle `rowHeight` across, no 280 u minimum; its
//             `text` is only the accessible name). `dimmed` dims either and keeps its focus; one
//             rule: Accept on a dimmed action of either kind fires `actionBlocked(key)`, never `actionAccepted` (the
//             owner says why in a status line or a toast), once per press. Wire `actionBlocked` too, or a dimmed
//             button does nothing. It plays no sound: an owner whose reason is a refusal plays Sfx.error().
//             The buttons are keyed: a new text or dimmed state keeps the button (and its focus); a primary button
//             stays while there are as many primary actions, a secondary one while its key stays.
//   status    [{ text, name, tone, bold, shown }]: the status lines; `tone` "" (`text`), "warning" (`warningText`)
//             or "error" (`errorText`), `bold` DemiBold, `shown` false hides the line
//   belowLine items between the line and the summary (the shell's controller line)
//   (default) items between the buttons and the status lines (a note in place of the buttons, a signer row, a
//             progress bar): they stack in a column 960 u wide
//   art       the `AppArt` (set its appId, appName and picture)
//   lineLabel, summaryLabel   the line's and the summary's Text, for an owner that names them
//
//   actionAccepted(key)   Accept on a button that is not dimmed
//   actionBlocked(key)    Accept on a dimmed button, primary or secondary
//   actionFocused(item)   a button took the active focus (the page scrolls to the header, picks its hints)
//   actionItems()         the buttons in focus order, for the page's focus grid
//
// The header is an Item, not a focus scope: the page owns the focus grid, and a button it gives the focus to
// (`focus = true` or forceActiveFocus()) is the page's focus item directly.
Item {
    id: header

    property real u: 1
    property var badges: []
    property string line
    property string summary
    property var actions: []
    property var status: []

    property alias belowLine: belowLineSlot.data
    default property alias extras: extrasSlot.data
    readonly property alias art: artItem
    readonly property alias lineLabel: lineText
    readonly property alias summaryLabel: summaryText

    signal actionAccepted(string key)
    signal actionBlocked(string key)
    signal actionFocused(Item item)

    readonly property real columnWidth: 960 * u // token-ok: component-local, 04 §5 "Game header" (left column)

    readonly property var primaryActions: actions.filter(a => a.primary === true)
    readonly property var secondaryActions: actions.filter(a => a.primary !== true)
    // The Repeaters' models: a count and a key string do not change with a text or a dimmed state.
    readonly property int primaryCount: primaryActions.length
    readonly property string secondaryKeys: secondaryActions.map(a => a.key).join("|")

    function actionItems() {
        const items = []
        for (let i = 0; i < primaryButtons.count; ++i)
            items.push(primaryButtons.itemAt(i))
        for (let i = 0; i < secondaryButtons.count; ++i)
            items.push(secondaryButtons.itemAt(i))
        return items.filter(b => b)
    }

    function secondaryAction(key) {
        return secondaryActions.find(a => a.key === key) ?? ({})
    }

    implicitHeight: Math.max(artItem.height, left.height)

    Column {
        id: left
        objectName: "gameHeaderColumn"
        width: header.columnWidth

        Row {
            objectName: "gameHeaderBadges"
            spacing: Theme.spaceXs * header.u
            height: 36 * header.u // token-ok: component-local, 04 §5 "Game header" (badge row)
            visible: header.badges.some(b => b.shown !== false)

            Repeater {
                model: header.badges.length
                delegate: Badge {
                    required property int index
                    readonly property var entry: header.badges[index] ?? ({})
                    objectName: entry.name ?? ""
                    visible: entry.shown !== false
                    u: header.u
                    text: entry.text ?? ""
                    kind: entry.kind ?? "neutral"
                    properName: entry.properName === true
                }
            }
        }

        Text {
            id: lineText
            visible: text !== ""
            width: parent.width
            topPadding: Theme.spaceS * header.u
            textFormat: Text.PlainText
            elide: Text.ElideRight
            text: header.line
            color: Theme.text
            font.pixelSize: Theme.typeBody * header.u
        }

        Column {
            id: belowLineSlot
            width: parent.width
        }

        Text {
            id: summaryText
            visible: text !== ""
            width: parent.width
            topPadding: Theme.spaceS * header.u
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            maximumLineCount: 2
            elide: Text.ElideRight
            lineHeightMode: Text.FixedHeight
            lineHeight: 40 * header.u // token-ok: component-local, 04 §5 "Game page" (summary lines)
            text: header.summary
            color: Theme.text
            font.pixelSize: Theme.typeBody * header.u
        }

        Item {
            objectName: "gameHeaderButtons"
            width: parent.width
            visible: header.actions.length > 0
            height: visible ? Theme.rowHeight * header.u + (Theme.spaceXl - Theme.spaceS) * header.u : 0

            Row {
                y: (Theme.spaceXl - Theme.spaceS) * header.u
                spacing: Theme.spaceM * header.u

                Repeater {
                    id: primaryButtons
                    model: header.primaryCount
                    delegate: PrimaryButton {
                        id: primary
                        required property int index
                        readonly property var action: header.primaryActions[index] ?? ({})
                        objectName: action.name ?? ""
                        width: Math.max(280 * header.u, implicitWidth) // token-ok: component-local, 04 §5 "Game page" (button minimum)
                        height: Theme.rowHeight * header.u
                        u: header.u
                        text: action.text ?? ""
                        dimmed: action.dimmed === true
                        onAccepted: header.actionAccepted(action.key)
                        onBlocked: header.actionBlocked(action.key)
                        onActiveFocusChanged: if (activeFocus) header.actionFocused(primary)
                    }
                }
                Repeater {
                    id: secondaryButtons
                    model: header.secondaryKeys !== "" ? header.secondaryKeys.split("|") : []
                    delegate: SecondaryButton {
                        id: secondary
                        required property string modelData
                        readonly property var action: header.secondaryAction(modelData)
                        objectName: action.name ?? ""
                        // An icon-only action is its circle, without the label buttons' minimum.
                        width: secondary.iconOnly ? implicitWidth : Math.max(280 * header.u, implicitWidth) // token-ok: component-local, 04 §5 "Game page" (button minimum)
                        height: Theme.rowHeight * header.u
                        u: header.u
                        text: action.text ?? ""
                        iconName: action.icon ?? ""
                        dimmed: action.dimmed === true
                        onAccepted: header.actionAccepted(modelData)
                        onBlocked: header.actionBlocked(modelData)
                        onActiveFocusChanged: if (activeFocus) header.actionFocused(secondary)
                    }
                }
            }
        }

        Column {
            id: extrasSlot
            width: parent.width
        }

        Column {
            objectName: "gameHeaderStatus"
            width: parent.width
            topPadding: Theme.spaceS * header.u
            spacing: Theme.spaceXs * header.u

            Repeater {
                model: header.status.length
                delegate: Text {
                    required property int index
                    readonly property var entry: header.status[index] ?? ({})
                    objectName: entry.name ?? ""
                    visible: entry.shown !== false
                    width: header.columnWidth
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    text: entry.text ?? ""
                    color: entry.tone === "error" ? Theme.errorText : entry.tone === "warning" ? Theme.warningText : Theme.text
                    font.pixelSize: Theme.typeCaption * header.u
                    font.weight: entry.bold === true ? Theme.weightDemiBold : Theme.weightRegular
                }
            }
        }
    }

    AppArt {
        id: artItem
        x: header.width - width
        width: 704 * header.u // token-ok: component-local, 04 §5 "Game header" (art)
        height: 396 * header.u // token-ok: component-local, 04 §5 "Game header" (art)
        radius: Theme.radiusM * header.u
        u: header.u
    }
}
