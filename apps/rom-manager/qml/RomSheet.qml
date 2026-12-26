import QtQuick
import RuyaKit

// The sheet of the ROM Manager's lists (04 §5.6 "Fix match", "Which system is it?"; RUY-1614, RUY-1872): a `GlassSheet` 996 u
// wide, centred, 120 u from the top, padding `spaceXl`, over the scrim: the title `typeTitle` DemiBold, the file's name (or how
// many files) `typeBody`, an optional sentence `typeCaption`, then what its user puts inside (a list), then one line that is
// always reserved: "Working…" while a call is open, or the refusal in `errorText` (which may wrap). Modal: it takes every key.
//
// **Little room** (a large UI size: the sheet would reach the hint bar): it fills the width between the margins at most and
// starts at the top safe area, the sentence gives way (`warning` stays, and then the padding is `spaceL`), and "Working…" or
// the refusal takes the place of the file's name (a long refusal two lines there, which the list gives up).
//
//   show(from)       opens it; the focus goes back to `from` when it closes
//   hide()           closes it and gives the focus back
//   wanted, room     the height (px) its list wants at most, and what it gets: `wanted`, or what little room leaves
//   listHeight       the height its list takes now
//   caption          that line: a refusal, or with a `captionColor` of its own what else there is to say
//   warning          one more sentence under the first, which stays in little room (what can't be undone)
//   titlePattern, titleName   a title with a name in it: the pattern has %1 for the name. On a line too short for both the name is
//                    elided, never the sentence (in Turkish its verb comes last); `title` stays whole, for a screen reader
//   covered          its question's card is up (RomConfirmDialog): only the scrim shows
//   prefix           the first part of its texts' object names ("fix": `fixTitle`, `fixCaption`)
FocusScope {
    id: sheet

    property real u: 1
    property bool shown: false
    property bool covered: false
    property Item returnTo: null
    property string prefix: "sheet"

    property string titlePattern: ""
    property string titleName: ""
    property string title: titleWith(titleName)
    function titleWith(name) {
        return titlePattern === "" ? "" : titlePattern.arg(name)
    }
    property string file
    property string sub: ""
    property string warning: ""
    property bool working: false
    property string caption: ""
    property color captionColor: Theme.errorText

    property real wanted: 0
    property real listHeight: 0
    default property alias content: slot.data

    readonly property real pad: (little && warning !== "" ? Theme.spaceL : Theme.spaceXl) * u
    readonly property real gap: Theme.spaceM * u
    readonly property real marginX: width * Theme.safeArea
    readonly property real marginY: height * Theme.safeArea
    // The sheet ends above the hint bar.
    readonly property real bandBottom: height - marginY - (Theme.glyphSize + Theme.spaceXs) * u
    readonly property real usualTop: 120 * u        // token-ok: component-local, 04 §5.6 "Fix match" (the sheet's top)
    // Its height without the padding and the list, the sentence that gives way not counted.
    readonly property real headHeight: titleText.implicitHeight + fileText.implicitHeight + (warning !== "" ? warningText.implicitHeight : 0) + gap
    readonly property bool little: usualTop + 2 * Theme.spaceXl * u + headHeight + (sub !== "" ? subText.implicitHeight : 0) + wanted + gap
                                   + workingText.implicitHeight > bandBottom
    // What a refusal of two lines needs more than the file's name, in whose place it stands.
    readonly property real secondLine: little && refused ? Math.max(0, captionText.implicitHeight - fileText.implicitHeight) : 0
    readonly property real room: little ? bandBottom - marginY - 2 * pad - headHeight - secondLine : wanted
    readonly property bool refused: caption !== "" && !working

    function show(from) {
        returnTo = from
        shown = true
        sheet.forceActiveFocus()
    }

    function hide() {
        shown = false
        const target = returnTo
        returnTo = null
        if (target && target.visible && target.enabled)
            target.forceActiveFocus()
    }

    visible: opacity > 0
    opacity: shown ? 1 : 0
    enabled: shown
    Behavior on opacity { NumberAnimation { duration: Theme.overlayMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }

    Rectangle {
        anchors.fill: parent
        color: Theme.scrim
    }

    GlassSheet {
        id: panel
        objectName: sheet.prefix + "SheetPanel"
        visible: !sheet.covered
        x: (sheet.width - width) / 2
        y: sheet.little ? sheet.marginY : sheet.usualTop
        width: Math.min(996 * sheet.u, sheet.width - 2 * sheet.marginX)     // token-ok: component-local, 04 §5.6 "Fix match"
        height: body.height + 2 * sheet.pad
        u: sheet.u
        shown: sheet.shown
    }

    TextMetrics {
        id: sentence
        font: titleText.font
        text: sheet.titleWith("")
    }
    TextMetrics {
        id: fittedName
        font: titleText.font
        text: sheet.titleName
        elide: Qt.ElideRight
        elideWidth: Math.max(1, Math.floor(body.width - sentence.advanceWidth) - 1)
    }

    Column {
        id: body
        visible: !sheet.covered
        x: panel.x + sheet.pad
        y: panel.y + sheet.pad
        width: panel.width - 2 * sheet.pad
        spacing: sheet.gap

        Column {
            width: parent.width

            Text {
                id: titleText
                objectName: sheet.prefix + "Title"
                width: parent.width
                elide: Text.ElideRight
                maximumLineCount: 1
                textFormat: Text.PlainText      // a game's own name may be in it
                text: sheet.titlePattern !== "" ? sheet.titleWith(fittedName.elidedText) : sheet.title
                color: Theme.text
                font.pixelSize: Theme.typeTitle * sheet.u
                font.weight: Theme.weightDemiBold
            }
            Item {
                width: parent.width
                height: fileText.implicitHeight + sheet.secondLine

                Text {
                    id: fileText
                    objectName: sheet.prefix + "File"
                    width: parent.width
                    visible: !sheet.little || !(sheet.working || sheet.refused)
                    textFormat: Text.PlainText      // a file's own name
                    elide: Text.ElideMiddle
                    maximumLineCount: 1
                    text: sheet.file
                    color: Theme.text
                    font.pixelSize: Theme.typeBody * sheet.u
                }
            }
            Text {
                id: subText
                objectName: sheet.prefix + "Sub"
                width: parent.width
                visible: sheet.sub !== "" && !sheet.little
                topPadding: Theme.spaceXs * sheet.u
                wrapMode: Text.Wrap
                text: sheet.sub
                color: Theme.text        // on the sheet's glass: text, never textDim (04 §2)
                font.pixelSize: Theme.typeCaption * sheet.u
            }
            Text {
                id: warningText
                objectName: sheet.prefix + "Warning"
                width: parent.width
                visible: sheet.warning !== ""
                wrapMode: Text.Wrap
                text: sheet.warning
                color: Theme.text
                font.pixelSize: Theme.typeCaption * sheet.u
            }
        }

        Item {
            id: slot
            width: parent.width
            height: sheet.listHeight
        }

        // The line under the list; its texts stand in the file's place while there is little room. Never both: a new call
        // clears the refusal.
        Item {
            id: statusLine
            objectName: sheet.prefix + "Status"
            visible: !sheet.little
            width: parent.width
            height: Math.max(workingText.implicitHeight, sheet.refused ? captionText.implicitHeight : 0)
        }
    }

    Item {
        parent: sheet.little ? fileText.parent : statusLine
        anchors.fill: parent

        Text {
            id: workingText
            objectName: sheet.prefix + "Working"
            width: parent.width
            anchors.verticalCenter: sheet.little ? parent.verticalCenter : undefined
            visible: sheet.working
            elide: Text.ElideRight
            maximumLineCount: 1
            text: qsTr("Working…")
            color: Theme.text
            font.pixelSize: Theme.typeCaption * sheet.u
        }

        Text {
            id: captionText
            objectName: sheet.prefix + "Caption"
            width: parent.width
            anchors.verticalCenter: sheet.little ? parent.verticalCenter : undefined
            visible: sheet.refused
            wrapMode: Text.Wrap
            elide: Text.ElideRight
            maximumLineCount: sheet.little ? 2 : 3
            textFormat: Text.PlainText      // a game's own title may be in it
            text: sheet.caption
            color: sheet.captionColor
            font.pixelSize: Theme.typeCaption * sheet.u
        }
    }

    // Modal: a key its user did not take stops here.
    Keys.onPressed: event => event.accepted = true
}
