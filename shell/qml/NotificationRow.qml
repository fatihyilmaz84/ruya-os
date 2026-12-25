pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// One item of the notification centre (RUY-2137, 04 §5.5 "Notification row"): one row for the bell's page and the Hub's tab.
//
// Left, in a 64 u slot, the cover of the item's game or app (`appId` through the Library), else a round badge with the item's
// icon or its kind's glyph. Line 1: the title (DemiBold while new) and the time. Line 2: the detail and, at its right end, the
// dot of a new item or the pin of a pinned one, then the options mark while the row is focused and has a menu; the mark's place
// is kept free, so the line is cut at the same letter with and without focus. A failure's detail starts with the `error` glyph, in
// `text`: no red reads on the focus fill over the backdrop's blobs (04 §5.5).
//
// 112 u high with one line each. The focused row shows its whole text, up to two lines of the title and three of the detail,
// and all of it where the list says so (`uncut`); a pinned one is never cut. The row grows by `lineStep` for each line more (an
// uncut one by the line's own height). The first line stays where it was.
//
// Display only: the owner has the keys and says what the item's menu is (`hasOptions`).
Item {
    id: row

    property real u: 1
    property var item: ({})
    property bool focused: false
    property bool fresh: false
    property string timeText: ""
    // It lies on an opaque panel (the Hub's rows' look) and not on a page (a Setting row's).
    property bool onPanel: false
    // The item has an Options menu, and it is open: the row keeps `selectedFill` without the ring.
    property bool hasOptions: false
    // Focused it shows every line it has, however many: its list scrolls through a row that is higher than itself.
    property bool uncut: false
    property bool anchored: false
    // A is held for that menu: the Hold ring at the right end, as on a Setting row (04 §5 "Hold ring").
    property bool holdShown: false
    property real holdProgress: 0

    readonly property string kind: item.kind ?? "info"
    readonly property bool pinned: item.pinned === true
    readonly property bool whole: pinned || (uncut && focused)
    readonly property bool hasBody: (item.body ?? "") !== ""
    readonly property bool failed: kind === "error" && hasBody
    // The Library's item of the game or app, {} for none: any installation of a game (RUY-137).
    readonly property var entry: (item.appId ?? "") !== "" && Library.items.length > 0 ? Library.itemForApp(item.appId) : ({})
    readonly property bool hasCover: entry.id !== undefined

    readonly property string glyph: (item.icon ?? "") !== "" ? item.icon : Notifications.kindGlyph(kind)
    // The same picture large (SideCover).
    readonly property var face: hasCover
        ? ({ key: String(item.id), itemId: entry.id, title: entry.title ?? "", art: entry.art, game: entry.kind === "game" })
        : ({ key: String(item.id), glyph: glyph, accent: glyph === "usb" ? "store" : "settings" })

    readonly property real cornerRadius: Theme.radiusL * u
    readonly property bool ringed: focused && !anchored
    readonly property real pad: Theme.spaceM * u
    readonly property real slot: 64 * u             // token-ok: the badge, 04 §5.5
    readonly property real lineStep: Math.round(Theme.typeBody * Theme.lineFactor * u)
    readonly property real detailLine: Math.round(Theme.typeCaption * Theme.lineFactor * u)
    readonly property real restHeight: 112 * u      // token-ok: a row of two lines, 04 §5.5
    // What a line more of the detail adds. An uncut row may have many: there each has its own height, so that the space under the
    // last one stays what it is over the first.
    readonly property real detailStep: uncut ? detailLine : lineStep
    readonly property real moreHeight: (titleText.lineCount - 1) * lineStep + (hasBody ? (bodyText.lineCount - 1) * detailStep : 0)
    readonly property real wholeHeight: restHeight + moreHeight
    // Where the first line starts with a detail under it; the title of an item without one stands in the middle.
    readonly property real textTop: (restHeight - lineStep - Theme.spaceXxs * u - detailLine) / 2

    implicitHeight: wholeHeight
    // Only the focus makes it grow or shrink before the player's eyes; a row that is new in the list has its height at once.
    property bool eased: false
    onFocusedChanged: eased = true
    Behavior on implicitHeight {
        enabled: row.eased
        NumberAnimation { duration: Theme.focusMs }
    }

    Accessible.role: Accessible.ListItem
    Accessible.name: [item.title ?? "", item.body ?? "", timeText,
                      pinned ? qsTr("Pinned") : (fresh ? qsTr("New") : "")].filter(t => t !== "").join(", ")

    Rectangle {
        id: card
        objectName: "notificationCard"
        anchors.fill: parent
        radius: row.cornerRadius
        color: row.anchored ? Theme.selectedFill
               : row.focused ? Theme.focusFill
               : row.onPanel || Theme.blurMax > 0 ? Theme.glass : Theme.glassOpaque     // no blur behind a page: opaque, as a Setting row
        border.width: row.ringed ? Theme.focusRingWidth * row.u : row.onPanel ? Theme.hairlineAt(row.u) : 0
        border.color: row.ringed ? Theme.focusRing : Theme.glassBorder
        Behavior on color { ColorAnimation { duration: Theme.focusMs } }
    }
    GlassLayers {
        anchors.fill: parent
        u: row.u
        visible: !row.onPanel
        radius: row.cornerRadius
        grain: false
        rim: !row.ringed        // the ring stands in for it
    }

    // The slot: the cover or the badge. It stands where it does in a row of two lines: a row that grows leaves it there, in view
    // at the row's first stop.
    Item {
        id: lead
        x: row.pad
        y: (row.restHeight - row.slot) / 2
        width: row.slot
        height: row.slot

        Loader {
            anchors.centerIn: parent
            active: row.hasCover
            sourceComponent: AppArt {
                objectName: "notificationCover"
                u: row.u
                width: 56 * row.u               // token-ok: component-local, 04 §5.5
                height: Theme.cardCoverHeight(width)
                radius: 12 * row.u              // token-ok: component-local, 04 §5.5
                appId: row.entry.id ?? ""
                appName: row.entry.title ?? ""
                picture: CoverArt.pictureOf(row.entry.art, row.entry.kind === "game")
                icon: row.entry.art?.icon ?? ""
                iconShare: CoverArt.iconShare
                monogramSize: Theme.typeHeadline
                cropKeep: 0
                decodeSize: CoverArt.decodeSize(width, height, Screen.devicePixelRatio)
            }
        }
        Rectangle {
            objectName: "notificationBadge"
            visible: !row.hasCover
            anchors.fill: parent
            radius: width / 2
            color: Theme.toastBackground        // the toast's ground under the badge's fill: the status colours read on that one only
            Rectangle {
                anchors.fill: parent
                radius: width / 2
                color: Theme.toastBadgeFill(row.kind)
            }
            Icon {
                objectName: "notificationGlyph"
                anchors.centerIn: parent
                u: row.u
                name: row.glyph
                color: Theme.toastColor(row.kind)
            }
        }
    }

    // The texts and the marks. The lines are there at once when the row grows, so they are cut at its edge until it has.
    Item {
        id: texts
        anchors { fill: parent; leftMargin: 2 * row.pad + row.slot; rightMargin: row.pad }
        clip: row.height < row.wholeHeight

        LineBox {
            id: titleBox
            line: titleText
            y: row.hasBody ? row.textTop : (row.restHeight + row.moreHeight - implicitHeight) / 2
            width: timeLabel.x - Theme.spaceM * row.u
            Text {
                id: titleText
                objectName: "notificationTitle"
                width: parent.width
                text: row.item.title ?? ""
                textFormat: Text.PlainText          // an app's words: never markup (T-286)
                color: Theme.text
                font.pixelSize: Theme.typeBody * row.u
                font.weight: row.fresh ? Theme.weightDemiBold : Theme.weightRegular
                lineHeightMode: Text.FixedHeight
                lineHeight: row.lineStep
                wrapMode: Text.Wrap
                elide: row.whole ? Text.ElideNone : Text.ElideRight
                maximumLineCount: row.whole ? undefined : row.focused ? 2 : 1
            }
        }
        Text {
            id: timeLabel
            objectName: "notificationTime"
            anchors.right: parent.right
            opacity: row.holdShown ? 0 : 1          // the Hold ring lies there
            y: row.textTop
            height: row.lineStep
            verticalAlignment: Text.AlignVCenter
            text: row.timeText
            color: Theme.text
            font.pixelSize: Theme.typeCaption * row.u
        }

        Icon {
            objectName: "notificationFailure"
            visible: row.failed
            y: bodyBox.y + (row.detailLine - height) / 2
            u: row.u
            size: 28            // token-ok: component-local, 04 §5.5
            name: "error"
            color: Theme.text
        }
        LineBox {
            id: bodyBox
            line: bodyText
            visible: row.hasBody
            x: row.failed ? (28 + Theme.spaceXs) * row.u : 0        // token-ok: the glyph before it
            y: titleBox.y + titleBox.implicitHeight + Theme.spaceXxs * row.u
            width: parent.width - x - marks.room
            Text {
                id: bodyText
                objectName: "notificationBody"
                width: parent.width
                text: row.item.body ?? ""
                textFormat: Text.PlainText
                color: Theme.text
                font.pixelSize: Theme.typeCaption * row.u
                lineHeightMode: Text.FixedHeight
                lineHeight: row.detailLine
                wrapMode: Text.Wrap
                elide: row.whole ? Text.ElideNone : Text.ElideRight
                maximumLineCount: row.whole ? undefined : row.focused ? 3 : 1
            }
        }

        // On the last line of the detail, in the same place when there is none.
        Row {
            id: marks
            objectName: "notificationMarks"
            // What the detail leaves free for them.
            readonly property real room: width > 0 ? width + Theme.spaceS * row.u : 0
            readonly property real lineCentre: row.textTop + row.detailLine / 2
                                               + (row.hasBody ? (bodyText.lineCount - 1) * (row.detailStep - row.detailLine) : 0)
            anchors { right: parent.right; verticalCenter: parent.bottom; verticalCenterOffset: -lineCentre }
            opacity: timeLabel.opacity
            spacing: 12 * row.u         // token-ok: component-local, 04 §5.5
            Icon {
                objectName: "notificationPin"
                visible: row.pinned
                anchors.verticalCenter: parent.verticalCenter
                u: row.u
                size: 32                // token-ok: component-local, 04 §5.5
                name: "push_pin"
                filled: true
                color: Theme.toastWarning
            }
            Rectangle {
                objectName: "notificationDot"
                visible: !row.pinned && row.fresh
                anchors.verticalCenter: parent.verticalCenter
                width: 14 * row.u       // token-ok: component-local, 04 §5.5
                height: width
                radius: width / 2
                color: Theme.text
            }
            Item {
                visible: row.hasOptions
                width: Theme.iconM * row.u
                height: width
                OptionsMark {
                    objectName: "notificationOptionsMark"
                    u: row.u
                    shown: row.ringed
                }
            }
        }
    }

    HoldRing {
        objectName: "notificationHoldRing"
        anchors { right: parent.right; rightMargin: Theme.spaceXs * row.u; verticalCenter: parent.verticalCenter }
        u: row.u
        shown: row.holdShown
        progress: row.holdProgress
    }
}
