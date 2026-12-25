pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Shapes
import RuyaShell

// The Options menu (04 §5, 02 §1.7, designed RUY-4): the context menu of the one focused item. A glass
// sheet 560 u wide in the Shell's modal layer (it takes every key; the Shell takes Guide before it), placed beside the item
// that opened it (a card or a pill), or at the right screen edge for a row or when neither side has
// room. A "listRow" is a row of a list page (Notifications): beside it when a side has room, else at the right screen edge,
// with its top on the row's; a row on a panel (the Ruya Hub's) has it beside the panel (`besideItem`). Its title is the item's name; its rows are `{ id, label, icon, divider }` (`divider: true` draws a
// hairline divider before that row, for a destructive one); at most 8. The sheet never passes the room between the top
// safe-area edge and the hint bar: at a large UI size the rows that do not fit scroll, whole rows at a time.
//
//   open(anchor, kind, name, rows, note)   kind: "card" | "pill" | "row" | "listRow"; `name`: the title, a string, or
//   { name, tail } for a device's name whose address tail stays whole when the line is cut (TailText, RUY-1176)
//   rows / note can be set again while it is open (a row's condition changed): the focus stays on the
//   same action if it is still there, else on the row now at that place.
//   activated(id)    a row was chosen; the menu has closed first and the focus is back on the item.
//   closed()         it closed (Back, the options button, a row, or `dismiss()`).
//
// `note` is the error note under the last row ("Store options are unavailable right now."); with no
// row at all the sheet holds the title and the note, or the title and "No options for this yet.".
// Under the sheet a light dim covers the screen, but for the item the menu belongs to (`hole`).
// The owner (the Shell) fills the rows and the note and does what a row means.
FocusScope {
    id: menu

    property real u: 1
    property real marginX: 0         // the safe area, in pixels
    property real marginY: 0

    property string title
    // The end of a device's address that follows `title` and stays whole when the title is cut (" (00:05)").
    property string titleTail: ""
    property var rows: []
    // The most rows a menu has (02 §1.7); the owner leaves rows out to stay within it.
    readonly property int maxRows: 8
    property string note
    property string kind: "card"          // "listRow" too: see above
    property Item anchor: null

    // True from open() to the moment it closes (the fade-out is still on screen after that).
    property bool shown: false
    // The focused row, by position and by action (kept when `rows` changes).
    property int current: 0
    property string currentId: ""
    // Where the sheet is (its place, without the slide-in): tests read these.
    property real placedX: 0
    property real placedY: 0
    property string placedSide: "right"        // "above" | "below" a pill, "right" | "left" of the anchor, or "edge"
    // Over card art or captions (Home, Games) the sheet is opaque `panel`; elsewhere `glassOpaque` (04 §5).
    property bool overArt: false
    // What a pill belongs to and the sheet keeps clear of when it fits neither above nor below the pill (Home's hero: its
    // title and both pills); null: the pill alone. For a "listRow" the panel the row is on. Set it before open().
    property Item besideItem: null
    // The row the pill stands in, when the sheet has its place beside that row (Home's hero): right of its last pill and of
    // `pillTitle`, the title over them, its bottom on the pills', no higher than `contentTop`. A title too long for that is
    // left out. Where it does not fit even then, or with no row: above, below or beside the pill. Set them before open().
    property Item pillRow: null
    property Item pillTitle: null
    property real contentTop: 0

    // The hint bar (Shell.modalHintsOf): Select only when there is a row to select.
    readonly property var modalHints: rows.length > 0
        ? [{ action: "accept", text: qsTr("Select") }, { action: "back", text: qsTr("Close") }]
        : [{ action: "back", text: qsTr("Close") }]

    signal activated(string id)
    signal closed()

    // ---- geometry (pixels; every token is in design pixels times u) ----
    readonly property real sheetWidth: 560 * u              // a literal of this component (04 §5)
    readonly property real innerWidth: sheetWidth - 2 * Theme.spaceS * u
    readonly property MenuRowPlaces places: MenuRowPlaces {
        rows: menu.rows
        u: menu.u
    }
    readonly property real rowHeight: places.rowHeight
    readonly property int rowCount: rows.length
    // A fixed line box (typeHeadline x 1.2, 41 u at 1080p), not the font's metrics: Windows and Fedora's fonts differ by 1 px.
    readonly property real titleHeight: Math.round(Theme.typeHeadline * Theme.lineFactor * u)
    readonly property real bodyTop: Theme.spaceL * u + titleHeight + Theme.spaceS * u     // where the rows (or the note) start

    // y of every row inside the rows layer, from the first row's top, dividers included.
    readonly property var rowTops: places.tops
    // The body lines have fixed line boxes too (lines x box), whatever the font's ascent and descent.
    readonly property real bodyLineBox: Math.round(Theme.typeBody * Theme.lineFactor * u)
    readonly property real noteLineBox: Math.round(Theme.typeCaption * Theme.lineFactor * u)
    readonly property real noteHeight: note.length > 0 ? noteText.lineCount * noteLineBox : 0
    // The lowest a sheet may reach: the hint bar's band starts here.
    readonly property real bottomLimit: height - marginY - Theme.hintBand(u)
    // What stands under the rows: the note, and the sheet's lower padding.
    readonly property real footHeight: (note.length > 0 ? Theme.spaceS * u + noteHeight : 0) + Theme.spaceS * u
    // As many whole rows as the room has, wherever they are scrolled to (at least one), and the height that shows them: the
    // same at every scroll place, so the sheet never changes its size under the keys.
    readonly property int visibleRows: {
        for (let n = rowCount; n > 1; --n) {
            if (rowsSpan(n) <= bottomLimit - marginY - bodyTop - footHeight + 0.5)
                return n
        }
        return Math.min(1, rowCount)
    }
    readonly property real viewHeight: rowCount > 0 ? rowsSpan(visibleRows) : 0
    // The height of `n` rows that follow each other, where they are tallest (a divider among them).
    function rowsSpan(n) {
        let span = 0
        for (let i = 0; i + n <= rowTops.length; ++i)
            span = Math.max(span, rowTops[i + n - 1] - rowTops[i] + rowHeight)
        return span
    }
    // The row at the top of the view, and the last one in it.
    property int firstRow: 0
    readonly property int lastRow: firstRow + visibleRows - 1
    // The focused row is in view, with the row before and the row after it when three fit (as SettingsPane does); scrolls as
    // little as it can.
    function keepInView() {
        const ahead = visibleRows > 2 ? 1 : 0
        const top = Math.max(Math.min(firstRow, current - ahead), current + ahead - visibleRows + 1)
        firstRow = Math.max(0, Math.min(rowCount - visibleRows, top))
    }
    onVisibleRowsChanged: keepInView()
    onRowTopsChanged: keepInView()

    readonly property real sheetHeight: {
        if (rowCount > 0)
            return bodyTop + viewHeight + footHeight
        const line = note.length > 0 ? noteHeight : emptyText.lineCount * bodyLineBox
        return bodyTop + line + Theme.spaceL * u
    }

    visible: shown || opacity > 0
    opacity: 0
    Accessible.role: Accessible.PopupMenu
    Accessible.name: qsTr("Options for %1").arg(title + titleTail)

    // ---- opening and closing ----
    property Item returnTo: null
    // Where the one journal line per opening goes (RUY-583, the VM check reads it); tests replace it.
    property var log: text => console.info(text)

    function open(anchorItem, anchorKind, name, newRows, newNote) {
        if (!shown)
            log("ruya-shell: options menu open (" + anchorKind + ")")
        closeAnim.stop()
        openAnim.stop()
        anchor = anchorItem
        kind = anchorKind
        title = typeof name === "string" ? name : name.name
        titleTail = typeof name === "string" ? "" : name.tail
        note = newNote ?? ""
        rows = newRows
        current = 0
        currentId = rows.length > 0 ? rows[0].id : ""
        keepInView()
        returnTo = Window.activeFocusItem
        place()
        shown = true
        trackAnchor()
        const side = placedSide === "edge" ? Theme.pageSlide * u : (placedSide === "right" || placedSide === "above" ? -1 : 1) * Theme.spaceM * u
        slideVertical = placedSide === "above" || placedSide === "below"
        // Above: rises into place (starts lower); below: sinks into place (starts higher).
        slide = slideVertical ? -side : side
        opacity = 0
        openAnim.start()
        menu.forceActiveFocus()
    }

    // Closes with the focus back on the item at once; the sheet fades out over `focusMs` without moving.
    function close() {
        if (!shown)
            return
        const target = menu.activeFocus ? returnTo : null
        finish()
        if (target && target.visible && target.enabled)
            target.forceActiveFocus()
        closed()
    }

    // The item went away or another screen (the Hub) took over: close without touching the focus.
    function dismiss() {
        if (!shown)
            return
        const mine = menu.activeFocus
        const target = returnTo
        finish()
        if (mine && target && target.visible && target.enabled)
            target.forceActiveFocus()
        closed()
    }

    function finish() {
        shown = false
        openAnim.stop()
        slide = 0
        closeAnim.restart()
    }

    function choose() {
        if (rows.length === 0)
            return
        const id = rows[current].id
        Sfx.select()
        close()
        activated(id)
    }

    function move(step) {
        const next = Math.max(0, Math.min(rows.length - 1, current + step))
        if (next === current)
            return
        current = next
        currentId = rows[next].id
        keepInView()
        Sfx.navigate()
    }

    // The rows changed while open: keep the focus on the same action, else on the row now at that place.
    onRowsChanged: {
        if (rows.length === 0) {
            current = 0
            return
        }
        const at = rows.findIndex(r => r.id === currentId)
        current = at >= 0 ? at : Math.max(0, Math.min(rows.length - 1, current))
        currentId = rows[current].id
        keepInView()
        if (shown)
            place()
    }
    onNoteChanged: if (shown) place()

    // ---- placement (02 §1.7) ----
    // The anchor's logical rectangle in this item (a card's own focus scale is not part of it: the
    // 1.08 is added below), from its centre, which does not move under the scale.
    function anchorRect() {
        const c = anchor.mapToItem(menu, anchor.width / 2, anchor.height / 2)
        return { left: c.x - anchor.width / 2, top: c.y - anchor.height / 2,
                 right: c.x + anchor.width / 2, bottom: c.y + anchor.height / 2, w: anchor.width, h: anchor.height }
    }

    // The sheet's place beside `pillRow`, or null where it does not fit there.
    function placeBesideRow(w, h, rightEdge) {
        if (kind !== "pill" || !pillRow)
            return null
        const gap = Theme.spaceM * u
        const end = pillRow.mapToItem(menu, pillRow.width, pillRow.height)
        const titleEnd = pillTitle ? pillTitle.mapToItem(menu, pillTitle.width, 0).x : 0
        let x = Math.max(end.x, titleEnd) + gap
        if (x + w > rightEdge)
            x = end.x + gap         // a title too long: over its end
        return x + w <= rightEdge && end.y - h >= contentTop ? Qt.point(x, end.y - h) : null
    }

    function place() {
        const w = sheetWidth
        const h = sheetHeight
        const rightEdge = menu.width - marginX
        let side = "edge"
        let x = rightEdge - w
        let y = 0
        if (kind === "listRow" && besideItem) {
            const beside = besideItem.mapToItem(menu, besideItem.width, 0).x + Theme.spaceM * u
            if (beside <= x) {
                side = "right"
                x = beside
            }
        } else if (kind !== "row" && anchor) {
            const r = anchorRect()
            const grow = kind === "card" ? (Theme.focusScale - 1) / 2 : 0      // 4 % of the width (1.08 scale)
            const gap = (Theme.focusRingOffset + Theme.focusRingWidth + Theme.spaceM) * u
            const besideTop = Math.max(marginY, Math.min(r.top - grow * r.h, bottomLimit - h))
            const besideRow = placeBesideRow(w, h, rightEdge)
            if (besideRow) {
                side = "right"
                x = besideRow.x
                y = besideRow.y
            } else if (kind === "pill" && r.top - gap - h >= marginY) {
                side = "above"
                x = Math.max(marginX, Math.min(r.left, rightEdge - w))
                y = r.top - gap - h
            } else if (kind === "pill" && r.bottom + gap + h <= bottomLimit) {
                side = "below"
                x = Math.max(marginX, Math.min(r.left, rightEdge - w))
                y = r.bottom + gap
            } else if (kind === "pill" && besideItem) {
                side = "right"
                x = Math.min(besideItem.mapToItem(menu, besideItem.width, 0).x + Theme.spaceM * u, rightEdge - w)
                y = besideTop
            } else if (r.right + grow * r.w + gap + w <= rightEdge) {
                side = "right"
                x = r.right + grow * r.w + gap
                y = besideTop
            } else if (r.left - grow * r.w - gap - w >= marginX) {
                side = "left"
                x = r.left - grow * r.w - gap - w
                y = besideTop
            }
        }
        if (kind === "listRow" && anchor)
            y = Math.max(marginY, Math.min(anchorRect().top, bottomLimit - Theme.spaceS * u - h))
        else if (side === "edge")
            y = Math.max(marginY, (marginY + bottomLimit) / 2 - h / 2)
        placedSide = side
        placedX = x
        placedY = y
    }

    // The dim's hole: the anchor's outline as it is drawn now (its scale and its page's slide included), in this item. A card's
    // is the outline of its art alone (a caption under it is dimmed with the page), a row's its bar, a pill's its own. An
    // anchor that is not on the screen has no hole; the sheet's fade-out ends over the last one.
    property rect hole
    property real holeRadius: 0

    function trackAnchor() {
        if (!anchor || !anchor.visible) {
            if (shown)
                hole = Qt.rect(0, 0, 0, 0)
            return
        }
        const card = anchor as CardBase
        const outlineHeight = card ? card.artHeight : anchor.height
        hole = anchor.mapToItem(menu, Qt.rect(0, 0, anchor.width, outlineHeight))
        holeRadius = (card ? card.artRadius : (anchor as SettingControl)?.cornerRadius
                      ?? (anchor as NotificationRow)?.cornerRadius ?? (anchor as HubRow)?.radius ?? outlineHeight / 2)
                     * hole.height / Math.max(1, outlineHeight)
    }
    // The item's view is gone, so the item left its list: no menu without its item.
    onAnchorChanged: if (!anchor) dismiss()

    // The sheet follows its anchor while it is open: a list that is still scrolling to the card when the
    // menu opens (Home's Continue playing) would otherwise leave it where the card was. The hole follows it until the
    // fade-out ends: a row that opens a page slides the item away under it. A Timer, not a
    // FrameAnimation: it also runs in a window that presents no frames (PATTERNS.md, T-460).
    Timer {
        objectName: "optionsFollow"
        interval: 16        // token-ok: one frame at 60 Hz, a poll and not an animation
        repeat: true
        running: menu.visible && menu.anchor !== null
        onTriggered: {
            if (menu.shown)
                menu.place()
            menu.trackAnchor()
        }
    }

    // ---- motion ----
    property real slide: 0
    property bool slideVertical: false
    ParallelAnimation {
        id: openAnim
        NumberAnimation { target: menu; property: "opacity"; from: 0; to: 1; duration: Theme.overlayMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap }
        NumberAnimation { target: menu; property: "slide"; to: 0; duration: Theme.overlayMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap }
    }
    NumberAnimation {
        id: closeAnim
        target: menu
        property: "opacity"
        to: 0
        duration: Theme.focusMs
    }

    // ---- the dim ----
    // One flat shape, no blur and no layer: it fades with the menu, so it is never there without one. The outer rectangle
    // reaches past the screen, whose edge would otherwise get its antialiased rim.
    Shape {
        objectName: "optionsDim"
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            fillRule: ShapePath.OddEvenFill
            fillColor: Theme.menuDim
            strokeColor: "transparent"

            PathRectangle {
                x: -Theme.spaceXs
                y: -Theme.spaceXs
                width: menu.width + 2 * Theme.spaceXs
                height: menu.height + 2 * Theme.spaceXs
            }
            PathRectangle {
                x: menu.hole.x
                y: menu.hole.y
                width: menu.hole.width
                height: menu.hole.height
                radius: menu.holeRadius
            }
        }
    }

    // ---- the sheet ----
    GlassShadow {
        objectName: "optionsShadow"
        x: sheet.x
        y: sheet.y
        width: sheet.width
        height: sheet.height
        u: menu.u
        radius: sheet.radius
        kind: "panel"
    }

    Rectangle {
        id: sheet
        objectName: "optionsSheet"
        x: menu.placedX + (menu.slideVertical ? 0 : menu.slide)
        y: menu.placedY + (menu.slideVertical ? menu.slide : 0)
        width: menu.sheetWidth
        height: menu.sheetHeight
        radius: Theme.radiusL * menu.u
        // No glass over what would read through it: art, or the rows of the panel it stands over for want of room.
        color: menu.overArt || (menu.besideItem && menu.placedSide === "edge") ? Theme.panel : Theme.glassOpaque

        GlassLayers {
            objectName: "optionsLayers"
            anchors.fill: parent
            u: menu.u
            radius: parent.radius
            grain: false                // nothing is blurred behind it
        }

        TailText {
            id: titleText
            objectName: "optionsTitle"
            x: (Theme.spaceS + Theme.spaceL) * menu.u
            y: Theme.spaceL * menu.u
            maxWidth: menu.sheetWidth - 2 * (Theme.spaceS + Theme.spaceL) * menu.u
            width: Math.min(implicitWidth, maxWidth)
            height: menu.titleHeight
            verticalAlignment: Text.AlignVCenter
            name: menu.title
            tail: menu.titleTail
            color: Theme.text
            font.pixelSize: Theme.typeHeadline * menu.u
            font.weight: Theme.weightDemiBold
        }

        Text {
            id: emptyText
            objectName: "optionsEmpty"
            visible: menu.rowCount === 0 && menu.note.length === 0
            x: (Theme.spaceS + Theme.spaceL) * menu.u
            y: menu.bodyTop
            width: menu.sheetWidth - 2 * (Theme.spaceS + Theme.spaceL) * menu.u
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            text: qsTr("No options for this yet.")
            color: Theme.text
            font.pixelSize: Theme.typeBody * menu.u
            lineHeightMode: Text.FixedHeight
            lineHeight: menu.bodyLineBox
        }

        Text {
            id: noteText
            objectName: "optionsNote"
            visible: menu.note.length > 0
            x: (Theme.spaceS + Theme.spaceL) * menu.u
            y: menu.rowCount > 0 ? menu.bodyTop + menu.viewHeight + Theme.spaceS * menu.u : menu.bodyTop
            width: menu.sheetWidth - 2 * (Theme.spaceS + Theme.spaceL) * menu.u
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            text: menu.note
            color: Theme.text
            font.pixelSize: Theme.typeCaption * menu.u
            lineHeightMode: Text.FixedHeight
            lineHeight: menu.noteLineBox
        }

        Item {
            id: rowsView
            objectName: "optionsView"
            x: Theme.spaceS * menu.u
            y: menu.bodyTop
            width: menu.innerWidth
            height: menu.viewHeight
            clip: menu.visibleRows < menu.rowCount

            // The rows share one coordinate space with the glide, so the highlight can move between them.
            Item {
                id: rowsLayer
                objectName: "optionsRows"
                y: -(menu.rowTops[menu.firstRow] ?? 0)
                width: menu.innerWidth
                height: menu.places.height

                FocusGlide {
                    id: glide
                    objectName: "optionsGlide"
                    u: menu.u
                    orientation: Qt.Vertical
                    shown: menu.shown && menu.rowCount > 0
                }

                Repeater {
                    id: rowRepeater
                    model: menu.rows

                    delegate: MenuRow {
                        id: row

                        required property int index
                        required property var modelData
                        // The scroll cue of every scrolling list: the first or last row in view while more lie beyond it.
                        readonly property bool peek: !focused && ((index === menu.firstRow && index > 0)
                                                                  || (index === menu.lastRow && index < menu.rowCount - 1))

                        objectName: "optionsRow_" + modelData.id
                        y: menu.rowTops[index] ?? 0
                        width: menu.innerWidth
                        u: menu.u
                        label: modelData.label
                        icon: modelData.icon ?? ""
                        focused: menu.current === index && menu.shown
                        glided: glide.active
                        opacity: peek ? Theme.peekOpacity : 1
                        Behavior on opacity { NumberAnimation { duration: Theme.focusMs } }

                        onFocusedChanged: if (focused) glide.target = row
                        Component.onCompleted: if (focused) glide.target = row
                    }
                }

                // Hairlines before the rows that ask for one, in the doubled gap above them.
                Repeater {
                    model: menu.rows

                    delegate: Rectangle {
                        required property int index
                        required property var modelData

                        objectName: "optionsDivider_" + modelData.id
                        visible: index > menu.firstRow && index <= menu.lastRow && modelData.divider === true
                        x: Theme.spaceL * menu.u
                        width: menu.innerWidth - 2 * Theme.spaceL * menu.u
                        height: Theme.hairlineAt(menu.u)
                        y: menu.places.dividerY(index)
                        color: Theme.glassBorder
                    }
                }
            }
        }
    }

    // A modal: every key is taken.
    Keys.onPressed: event => {
        const k = event.key
        if (BackKey.isBackOrBackspace(k) || k === Qt.Key_Menu) {
            if (!event.isAutoRepeat) {
                Sfx.back()
                menu.close()
            }
        } else if (k === Qt.Key_Up) {
            menu.move(-1)
        } else if (k === Qt.Key_Down) {
            menu.move(1)
        } else if (k === Qt.Key_Return || k === Qt.Key_Enter) {
            if (!event.isAutoRepeat)
                menu.choose()
        }
        event.accepted = true
    }
    Keys.onReleased: event => { event.accepted = true }
}
