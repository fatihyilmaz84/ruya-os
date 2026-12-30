pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The sheet "Avatar and colour" (04 §5.19), over Edit profile and over Add profile: the person's avatars, the letter
// first, above the ten colours, with a preview of what has the focus. Fill the screen with it.
//
//   personName, avatar, colorId   what the person has now. The dots, and the colour of the whole grid, are drawn from
//                                 these alone, so a choice shows when the owner has it
//   avatarChosen(id), colorChosen(id)   A on an avatar or a colour; the sheet stays open
//   open(), close(), closed()     the focus goes to the chosen avatar, and back to the item that had it
//   refusal                       why the last choice was not saved: it stands in the place of the preview's word, or of the
//                                 title without a preview, until the next key
//   scrimShown                    off where the host draws the scrim already (a FormSheet)
//
// Moving the focus changes the preview only. Where the avatars and the colours do not all fit they scroll together, by
// whole rows; what is not whole in view is dimmed, the scroll cue of a pane. A screen too narrow for the preview has a
// small disc before the title instead.
FocusScope {
    id: sheet

    property real u: 1
    property bool shown: false
    property bool scrimShown: true
    property string personName
    property string avatar
    property string colorId
    property string refusal
    property var avatars: ProfileLooks.avatars

    readonly property bool shadeOnBand: true    // Theme.qml, "Hint shade"
    readonly property var modalHints: [{ action: "accept", text: qsTr("Choose") }, { action: "back", text: qsTr("Close") }]

    signal avatarChosen(string id)
    signal colorChosen(string id)
    signal closed()

    // ---- what is chosen, and what has the focus ----
    readonly property int chosenAvatar: Math.max(0, avatars.findIndex(a => a.id === avatar))
    readonly property int chosenColor: Math.max(0, Profiles.colors.findIndex(c => c.id === colorId))
    property bool onColors: false
    property int avatarAt: 0            // kept while the focus is on the colours: Up returns to it
    property int colorAt: 0
    readonly property var seenAvatar: avatars[onColors ? chosenAvatar : avatarAt] ?? avatars[0]
    readonly property var seenColor: Profiles.colors[onColors ? colorAt : chosenColor]
    readonly property string seenWord: onColors ? seenColor.name : seenAvatar.name

    // ---- geometry: design px, times u (04 §5.19) ----
    readonly property real avatarDisc: 96               // token-ok: component-local, 04 §5.19
    readonly property real colorDisc: 64                // token-ok: component-local, 04 §5.19
    readonly property real previewWidth: 300            // token-ok: component-local, 04 §5.19
    readonly property real gap: Theme.spaceM
    readonly property real rowStep: avatarDisc + gap
    readonly property real cardWidth: u > 0 ? Math.min(1296, width / u - 96) : 1296     // token-ok: component-local, 04 §5.19
    readonly property real innerWidth: cardWidth - 2 * Theme.spaceXl
    readonly property bool previewShown: innerWidth >= 1100                             // token-ok: component-local, 04 §5.19
    readonly property real gridWidth: innerWidth - (previewShown ? previewWidth + Theme.spaceXl : 0)
    readonly property int columns: Math.max(1, Math.min(7, Math.floor((gridWidth + gap) / rowStep)))
    readonly property int rowCount: Math.ceil(avatars.length / columns)
    readonly property real colorGap: Math.min(Theme.spaceS, Math.floor((gridWidth - 10 * colorDisc) / 9))

    readonly property real titleHeight: Math.round(Theme.typeTitle * Theme.lineFactor)
    readonly property real labelHeight: Math.round(Theme.typeBody * Theme.lineFactor)
    readonly property real labelTop: rowCount * rowStep
    readonly property real colorsTop: labelTop + labelHeight + Theme.spaceS
    readonly property real contentHeight: colorsTop + colorDisc
    readonly property real chrome: 2 * Theme.spaceXl + titleHeight + Theme.spaceM
    readonly property real bandHeight: u > 0 ? Math.max(0, Theme.bandBottom(height, u) - Theme.bandTop(height)) / u : 0
    readonly property real cardHeight: Math.min(bandHeight, chrome + contentHeight)
    readonly property real viewHeight: Math.max(0, cardHeight - chrome)

    // ---- scrolling ----
    readonly property bool scrolls: contentHeight > viewHeight + 0.5
    readonly property int wholeRows: Math.max(1, Math.floor((viewHeight + gap) / rowStep))
    property int topRow: 0
    // The row on top while the colours have the focus: the first from which all below it is in view. `rowCount`, the
    // colours' own label, where not even one row of avatars fits above them.
    readonly property int colorsTopRow: Math.max(0, Math.min(rowCount, Math.ceil((contentHeight - viewHeight - 0.5) / rowStep)))
    readonly property real scrollY: !scrolls ? 0 : (onColors ? colorsTopRow : topRow) * rowStep

    function keepInView() {
        const row = Math.floor(avatarAt / columns)
        topRow = Math.max(0, Math.min(row, Math.max(topRow, row - wholeRows + 1)))
    }
    onColumnsChanged: keepInView()
    onWholeRowsChanged: keepInView()

    function strengthOf(top, height) {
        return top >= scrollY - 0.5 && top + height <= scrollY + viewHeight + 0.5 ? 1 : Theme.peekOpacity
    }

    Accessible.role: Accessible.Dialog
    Accessible.name: titleText.text
    Accessible.description: refusal

    FocusReturn { id: focusReturn; owner: sheet }

    function open() {
        focusReturn.note(Window.activeFocusItem)
        shown = true
        Sfx.open()
        refusal = ""
        onColors = false
        topRow = 0
        forceActiveFocus()
        focusAvatar(chosenAvatar)
    }

    function close() {
        if (!shown)
            return
        const had = activeFocus
        shown = false
        const back = focusReturn.take(had)
        if (had)
            back?.forceActiveFocus()
        closed()
    }

    function focusAvatar(at) {
        if (onColors)                   // the rows stay where the colours had them
            topRow = Math.min(colorsTopRow, rowCount - 1)
        onColors = false
        avatarAt = at
        keepInView()
        avatarDiscs.itemAt(at).forceActiveFocus()
    }
    function focusColor(at) {
        onColors = true
        colorAt = at
        colorDiscs.itemAt(at).forceActiveFocus()
    }

    // One step; at an edge nothing happens. Down from a column that the short last row does not reach goes to its last disc.
    function step(dx, dy) {
        if (onColors) {
            const to = Math.max(0, Math.min(Profiles.colors.length - 1, colorAt + dx))
            if (dy < 0)
                focusAvatar(avatarAt)
            else if (to !== colorAt)
                focusColor(to)
            else
                return
        } else {
            const row = Math.floor(avatarAt / columns)
            const last = avatars.length - 1
            const to = dy === 0 ? avatarAt + dx : Math.min(last, avatarAt + dy * columns)
            if (dy > 0 && row === rowCount - 1)
                focusColor(chosenColor)
            else if (to >= 0 && to <= last && (dy !== 0 || Math.floor(to / columns) === row))
                focusAvatar(to)
            else
                return
        }
        Sfx.navigate()
    }

    function choose() {
        Sfx.select()
        if (onColors)
            colorChosen(seenColor.id)
        else
            avatarChosen(seenAvatar.id)
    }

    visible: shown || opacity > 0
    opacity: shown ? 1 : 0
    enabled: shown
    Behavior on opacity { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }

    Rectangle {
        objectName: "lookScrim"
        anchors.fill: parent
        visible: sheet.scrimShown
        color: Theme.scrim
    }

    // One disc to choose: a person's focus ring and scale, and the dot of the chosen one. `plain`: a colour, without anybody
    // on it.
    component Choice: Item {
        id: choice

        property string word
        property bool chosen: false
        property bool plain: false
        property alias letterOf: disc.name
        property alias fill: disc.fill
        property alias picture: disc.picture

        height: width
        z: activeFocus ? 1 : 0
        scale: activeFocus ? Theme.focusScale : 1
        Behavior on scale { NumberAnimation { duration: Theme.focusMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide } }

        Accessible.role: Accessible.RadioButton
        Accessible.name: chosen ? qsTr("%1, chosen", "Read aloud: an avatar or a colour").arg(word) : word
        Accessible.focusable: true
        Accessible.checkable: true
        Accessible.checked: chosen

        PersonDisc {
            id: disc
            anchors.fill: parent
            visible: !choice.plain
        }
        Rectangle {
            objectName: "lookPlain"
            anchors.fill: parent
            visible: choice.plain
            radius: width / 2
            color: disc.fill
        }
        ArtRing {
            objectName: "lookRing"
            anchors.fill: parent
            radius: width / 2
            u: sheet.u
            ringWidth: Theme.personRingWidth
            shown: choice.activeFocus
            edge: disc.picture.toString() !== ""
        }
        Rectangle {
            objectName: "lookDot"
            visible: choice.chosen
            anchors { right: parent.right; bottom: parent.bottom; margins: -6 * sheet.u } // token-ok: component-local, 04 §5.19
            width: 36 * sheet.u         // token-ok: component-local, 04 §5.19
            height: width
            radius: width / 2
            color: Theme.primaryFill
            Icon {
                anchors.centerIn: parent
                u: sheet.u
                size: 28                // token-ok: component-local, 04 §5.19
                name: "check"
                color: Theme.onPrimary
            }
        }
    }

    GlassSheet {
        id: card
        objectName: "lookCard"
        anchors.horizontalCenter: parent.horizontalCenter
        y: Theme.bandTop(sheet.height) + (sheet.bandHeight - sheet.cardHeight) / 2 * sheet.u
        width: sheet.cardWidth * sheet.u
        height: sheet.cardHeight * sheet.u
        u: sheet.u
        shown: sheet.shown

        PersonDisc {
            id: smallPreview
            objectName: "lookSmallPreview"
            visible: !sheet.previewShown
            x: Theme.spaceXl * sheet.u
            y: x
            width: sheet.previewShown ? 0 : sheet.titleHeight * sheet.u     // 0: it decodes nothing
            name: sheet.personName
            fill: sheet.seenColor.value
            picture: sheet.seenAvatar.picture
        }
        Text {
            id: titleText
            objectName: "lookTitle"
            x: smallPreview.x + (sheet.previewShown ? 0 : smallPreview.width + Theme.spaceM * sheet.u)
            y: smallPreview.y
            width: parent.width - Theme.spaceXl * sheet.u - x
            height: sheet.titleHeight * sheet.u
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            visible: !refusalTitle.visible
            text: qsTr("Avatar and colour")
            color: Theme.text
            font.pixelSize: Theme.typeTitle * sheet.u
            font.weight: Theme.weightDemiBold
        }
        Text {
            id: refusalTitle
            objectName: "lookRefusalTitle"
            visible: !sheet.previewShown && sheet.refusal !== ""
            anchors.fill: titleText
            verticalAlignment: Text.AlignVCenter
            wrapMode: Text.Wrap
            maximumLineCount: 2
            elide: Text.ElideRight
            text: sheet.refusal
            color: Theme.errorText
            font.pixelSize: Theme.typeCaption * sheet.u
        }

        Column {
            id: preview
            objectName: "lookPreview"
            visible: sheet.previewShown
            x: Theme.spaceXl * sheet.u
            // 120 under the top of the avatars, or centred beside them where they are lower than that leaves room for.
            y: view.y + view.margin + Math.max(0, Math.min(120 * sheet.u, (sheet.viewHeight * sheet.u - height) / 2)) // token-ok: component-local, 04 §5.19
            width: sheet.previewWidth * sheet.u
            spacing: Theme.spaceM * sheet.u

            PersonDisc {
                objectName: "lookPreviewDisc"
                anchors.horizontalCenter: parent.horizontalCenter
                width: sheet.previewShown ? Theme.avatarSize * sheet.u : 0
                name: sheet.personName
                fill: sheet.seenColor.value
                picture: sheet.seenAvatar.picture
            }
            Text {
                objectName: "lookPreviewName"
                visible: sheet.personName.trim() !== ""     // a new profile before its name is typed
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                textFormat: Text.PlainText
                text: sheet.personName
                color: Theme.text
                font.pixelSize: Theme.typeHeadline * sheet.u
                font.weight: Theme.weightDemiBold
            }
            Text {
                objectName: "lookWord"
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                text: sheet.refusal !== "" ? sheet.refusal : sheet.seenWord
                color: sheet.refusal !== "" ? Theme.errorText : Theme.text
                font.pixelSize: Theme.typeBody * sheet.u
            }
        }

        // The avatars and, under them, the colours. The clip is wider by what a focused disc and its dot draw outside.
        Item {
            id: view
            objectName: "lookView"
            readonly property real margin: Theme.spaceM / 2 * sheet.u
            x: (Theme.spaceXl + sheet.innerWidth - sheet.gridWidth) * sheet.u - margin
            y: smallPreview.y + (sheet.titleHeight + Theme.spaceM) * sheet.u - margin
            width: sheet.gridWidth * sheet.u + 2 * margin
            height: sheet.viewHeight * sheet.u + 2 * margin
            clip: true

            Item {
                x: view.margin
                y: view.margin - sheet.scrollY * sheet.u
                width: sheet.gridWidth * sheet.u
                height: sheet.contentHeight * sheet.u

                Repeater {
                    id: avatarDiscs
                    model: sheet.avatars

                    Choice {
                        required property int index
                        required property var modelData
                        readonly property real rowTop: Math.floor(index / sheet.columns) * sheet.rowStep
                        objectName: "lookAvatar_" + modelData.id
                        x: index % sheet.columns * sheet.rowStep * sheet.u
                        y: rowTop * sheet.u
                        width: sheet.avatarDisc * sheet.u
                        opacity: sheet.strengthOf(rowTop, sheet.avatarDisc)
                        word: modelData.name
                        chosen: index === sheet.chosenAvatar
                        letterOf: sheet.personName
                        fill: Profiles.colors[sheet.chosenColor].value
                        picture: modelData.picture
                    }
                }

                Text {
                    objectName: "lookColorLabel"
                    y: sheet.labelTop * sheet.u
                    height: sheet.labelHeight * sheet.u
                    verticalAlignment: Text.AlignVCenter
                    opacity: sheet.strengthOf(sheet.labelTop, sheet.labelHeight)
                    text: qsTr("Colour")
                    color: Theme.text
                    font.pixelSize: Theme.typeBody * sheet.u
                    font.weight: Theme.weightDemiBold
                }

                Repeater {
                    id: colorDiscs
                    model: Profiles.colors

                    Choice {
                        required property int index
                        required property var modelData
                        objectName: "lookColor_" + modelData.id
                        x: index * (sheet.colorDisc + sheet.colorGap) * sheet.u
                        y: sheet.colorsTop * sheet.u
                        width: sheet.colorDisc * sheet.u
                        opacity: sheet.strengthOf(sheet.colorsTop, sheet.colorDisc)
                        word: qsTr("Colour: %1", "Read aloud").arg(modelData.name)
                        chosen: index === sheet.chosenColor
                        plain: true
                        fill: modelData.value
                    }
                }
            }
        }
    }

    // Nothing leaves the modal.
    Keys.onPressed: event => {
        event.accepted = true
        if (!event.isAutoRepeat)
            refusal = ""
        if (BackKey.isBackOrBackspace(event.key))
            ControlState.once(event, () => { Sfx.back(); close() })
        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
            ControlState.once(event, choose)
        else if (event.key === Qt.Key_Left)
            step(-1, 0)
        else if (event.key === Qt.Key_Right)
            step(1, 0)
        else if (event.key === Qt.Key_Up)
            step(0, -1)
        else if (event.key === Qt.Key_Down)
            step(0, 1)
    }
    Keys.onReleased: event => { event.accepted = true }
}
