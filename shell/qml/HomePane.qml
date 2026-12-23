pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Settings -> Home (RUY-1883, 02 §1.10, 04 §5.7): the signed-in profile's rows of Home in its order, each with a switch
// (off: the row is hidden) and a Move chip (RUY-2077: Right reaches it, Accept picks the row up), then the items it has hidden, by title; Accept on one shows it on Home again. Not in the list
// for a guest, who changes no Home (SettingsPage). Nothing is read here: the Library has the profile's Home since the
// sign-in.
//
// Home changes when the Library has answered. The Shell says why nothing changed (its toast, as for the menus on Home);
// here the switch goes back.
SettingsPane {
    id: pane

    HomeRowModel {
        id: home
        items: Library.items
        layout: Library.homeRows
        hiddenIds: Library.hiddenItemIds
    }

    // Moving a row, as on Home (02 §1.10). Hidden rows are listed here, so a step passes them one by one.
    HomeReorder {
        id: order
        ids: home.allRows.map(r => r.id)
        stored: Library.homeRows.map(r => r.id)
    }
    readonly property var rowsDrawn: order.arrange(home.allRows.map(r => r.id))

    // At a UI size of 200 % a row has no room for its name beside the switch and the chip. The name has a line to itself then;
    // the switch and the chip, as its glyph, stand under it, and the Moving badge in the place of both.
    readonly property bool narrow: width < 480 * u      // token-ok: component-local, 04 §5.7

    // The rows follow the lists by id and stay, with the focus, when something else changes.
    IdModel { id: rowIds }
    IdModel { id: hiddenIds }
    readonly property string listed: rowsDrawn.join("|") + "||" + home.hiddenItems.map(i => i.id).join("|")
    onListedChanged: sync()
    Component.onCompleted: sync()
    function sync() {
        const before = focusedRowIndex()        // to put the focus on a neighbour if its row goes
        rowIds.sync(rowsDrawn)
        hiddenIds.sync(home.hiddenItems.map(i => i.id))
        if (before >= 0)
            Qt.callLater(refocusNear, before)
        reflow()
        if (order.gliding)
            ensureFocusedVisible()              // now, not after: the scroll is a part of the glide (RowSwitch.place)
    }

    component RowSwitch: ToggleRow {
        id: row
        required property string itemId
        readonly property var entry: home.allRows.find(r => r.id === itemId) ?? ({})
        readonly property bool shownOnHome: !(entry.hidden ?? false)

        objectName: "rowHome_" + itemId
        u: pane.u
        label: entry.title ?? ""
        detail: itemId.startsWith("app:") ? qsTr("App row") : ""
        trailingLine: pane.narrow ? Theme.rowHeight * u : 0
        height: pane.narrow ? trailingLine + (hasDetail ? 84 : 56) * u        // token-ok: the name's line, component-local, 04 §5.7
              : (hasDetail ? 112 : Theme.rowHeight) * u       // token-ok: a row with a second line, 04 §5 "Setting rows"
        cornerRadius: Theme.rowHeight * u / 2
        onToggled: checked => Library.setHomeRowHidden(itemId, !checked)

        trackInset: (Theme.spaceXs + Theme.spaceS) * u + chip.width
        trackShown: !(lifted && pane.narrow)
        partFocused: chip.activeFocus && !lifted
        partHints: lifted ? order.hints
                 : chip.activeFocus ? (chip.usable ? [{ action: "accept", text: qsTr("Move") }] : []).concat([{ action: "back", text: qsTr("Back") }]) : null

        lifted: order.lifted === itemId
        onLiftedChanged: pane.soloRow = lifted ? row : null
        scale: lifted ? 1.02 : 1            // token-ok: a lifted settings row, component-local, 04 §5.7
        Behavior on scale { NumberAnimation { duration: Theme.focusMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide } }
        z: lifted ? 1 : 0
        property real raise: lifted ? 8 * u : 0     // token-ok: a lifted settings row, component-local, 04 §5.7
        Behavior on raise { NumberAnimation { duration: Theme.focusMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide } }
        // Where it is drawn in the view: behind its place there for the time of a glide. The view scrolls with a step at once,
        // so in a pane one row high the lifted row stays where it is and the others pass.
        property real place: y - pane.scrollY
        Behavior on place {
            enabled: order.gliding
            NumberAnimation { duration: Theme.glideMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide }
        }
        transform: Translate { y: row.place - (row.y - pane.scrollY) - row.raise }

        GlassShadow {
            z: -1
            anchors.fill: parent
            u: row.u
            radius: row.cornerRadius
            kind: "move"
            active: row.lifted
        }

        Keys.onRightPressed: {
            chip.forceActiveFocus()
            Sfx.navigate()
        }

        // The Move chip (04 §5.7). It keeps the focus while the row is lifted; the Moving badge then stands in its place.
        Rectangle {
            id: chip
            objectName: "rowHomeMove_" + row.itemId
            readonly property bool ringed: activeFocus && !row.lifted
            // Not while a dropped row waits for the changed Home, nor for the only row.
            readonly property bool usable: order.lifted !== "" || order.canLift(row.itemId)

            anchors { right: parent.right; rightMargin: Theme.spaceXs * row.u; verticalCenter: parent.top; verticalCenterOffset: row.trailingCenter }
            width: Math.max(pane.narrow ? height : chipText.implicitWidth + 2 * Theme.spaceL * row.u, row.lifted ? badge.implicitWidth : 0)
            height: Theme.buttonHeight * row.u
            radius: height / 2
            color: row.lifted ? "transparent" : ringed ? Theme.focusFill : Theme.glass
            border.width: row.lifted ? 0 : ringed ? Theme.focusRingWidth * row.u : Theme.hairlineAt(row.u)
            border.color: ringed ? Theme.focusRing : Theme.glassBorder

            Accessible.role: Accessible.Button
            Accessible.name: row.lifted ? order.spoken(row.label) : row.label + ", " + chipText.text
            Accessible.focusable: true

            Text {
                id: chipText
                anchors.centerIn: parent
                visible: !row.lifted && !pane.narrow
                text: qsTr("Move")
                color: Qt.alpha(Theme.text, chip.usable ? 1 : Theme.disabledOpacity)
                font.pixelSize: Theme.typeBody * row.u
            }
            Icon {
                objectName: "rowHomeMoveIcon_" + row.itemId
                anchors.centerIn: parent
                visible: !row.lifted && pane.narrow
                u: row.u
                name: "swap_vert"
                color: chipText.color
            }
            MovingBadge {
                id: badge
                objectName: "rowHomeMoving_" + row.itemId
                anchors.centerIn: parent
                u: row.u
                visible: row.lifted
                place: order.place
                count: order.count
                // Beside the name and the switch the name comes first: the badge says it with its glyph and the numbers then.
                maxWidth: pane.narrow ? Infinity
                        : Math.max(shortWidth, row.width - row.labelLeft - row.labelWanted - row.trackWidth - (2 * Theme.spaceS + Theme.spaceXs) * row.u - 1)
            }

            onActiveFocusChanged: if (!activeFocus) order.cancel()
            Keys.onPressed: event => {
                if (order.press(event))
                    return
                if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                    ControlState.once(event, () => {
                        if (order.lift(row.itemId))
                            Sfx.select()
                    })
                } else if (event.key === Qt.Key_Left) {
                    chip.focus = false          // the row itself again
                    Sfx.navigate()
                    event.accepted = true
                } else if (event.key === Qt.Key_Right) {
                    event.accepted = true       // nothing to the right of it
                } else if ([Qt.Key_Up, Qt.Key_Down, Qt.Key_Tab, Qt.Key_Backtab].includes(event.key) || BackKey.isBackOrBackspace(event.key)) {
                    chip.focus = false          // the pane goes on from the row
                }
            }
        }

        Binding { target: row; property: "checked"; value: row.shownOnHome }
        Connections {
            target: Library
            function onHomeCallFinished(call, target, status, hidden) {
                if (target === row.itemId && status !== "ok")
                    row.checked = row.shownOnHome
            }
        }
    }

    Repeater {
        model: rowIds
        RowSwitch {}
    }

    GroupLabel {
        u: pane.u
        text: qsTr("Hidden items")
    }

    // Library1 lists a hidden game once it has read it, so an empty list means nothing before that.
    SettingRow {
        readonly property bool read: Library.homeLoaded && Library.itemsLoaded
        objectName: "rowHomeNothingHidden"
        kind: "info"
        enabled: false
        u: pane.u
        visible: hiddenIds.count === 0
        label: read ? qsTr("Nothing is hidden.") : qsTr("Loading…")
    }

    Repeater {
        model: hiddenIds
        SettingRow {
            required property string itemId
            objectName: "rowHomeHidden_" + itemId
            kind: "item"
            u: pane.u
            label: home.hiddenItems.find(i => i.id === itemId)?.title ?? ""
            value: qsTr("Show on Home")
            acceptVerb: qsTr("Show")
            onActivated: Library.setItemHidden(itemId, false)
        }
    }
}
