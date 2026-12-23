pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// Small status pill (04 §5): one or two words in caps. kind: neutral | success | info | warning | error (RUY-802).
// As wide as its words. An owner with less room sets `maxWidth`, or a smaller `width`: the words elide (RUY-1954).
// Internal (RUY-2077): a badge that names a `glyph` never elides. Where its words do not fit `maxWidth` it shows the glyph with
// `glyphText` (the same in a few characters), or the glyph alone; the accessible name keeps the words.
Rectangle {
    id: badge

    property string text
    property string kind: "neutral"
    property string glyph: ""
    property string glyphText: ""
    // The widest text that `text` and `glyphText` become while the badge shows (a number that counts): room is kept for it,
    // so nothing beside the badge moves.
    property string roomText: ""
    property string glyphRoomText: ""
    property real maxWidth: Infinity
    // The text is a product or brand name that is not translated: its capitals do not follow the UI language (CapsText).
    property bool properName: false
    property real u: 1
    // A pill over art (the card's state pill): its own opaque fill (toastBackground) so the word reads at
    // 4.5:1 over any art tint; the status colour is the word and a 4 px edge only (04 §5 Art card, T-147).
    property bool solid: false
    readonly property real edge: solid ? 4 * u + Theme.spaceXs * u : 0

    readonly property color tone: kind === "success" ? Theme.toastSuccess
                                : kind === "info" ? Theme.toastInfo
                                : kind === "warning" ? Theme.toastWarning
                                : kind === "error" ? Theme.toastError
                                : Theme.textDim

    readonly property real around: 2 * Theme.spaceS * u + edge
    readonly property real wordsWidth: Math.max(label.implicitWidth, Math.ceil(roomMetrics.advanceWidth)) + around
    readonly property real glyphWidth: Theme.typeMicro * u + around
    readonly property real shortWidth: glyphWidth + Theme.spaceXxs * u + Math.ceil(shortMetrics.advanceWidth)
    readonly property bool wordsShown: glyph === "" || wordsWidth <= maxWidth
    readonly property bool shortShown: !wordsShown && glyphText !== "" && shortWidth <= maxWidth

    implicitWidth: Math.min(maxWidth, wordsShown ? wordsWidth : shortShown ? shortWidth : glyphWidth)
    implicitHeight: label.implicitHeight + Theme.spaceXs * u
    radius: height / 2
    color: solid ? Theme.toastBackground
         : kind === "neutral" ? Theme.background
         : Theme.badgeFill(tone)
    border.color: Theme.glassBorder
    border.width: kind === "neutral" ? Theme.hairlineAt(u) : 0

    Accessible.role: Accessible.StaticText
    Accessible.name: text

    Rectangle {
        objectName: "badgeEdge"
        visible: badge.solid
        x: Theme.spaceXs * badge.u
        width: 4 * badge.u
        height: parent.height / 2
        radius: width / 2
        anchors.verticalCenter: parent.verticalCenter
        color: badge.tone
    }

    TextMetrics {
        id: roomMetrics
        font: label.font
        text: CapsText.upper(badge.roomText, badge.properName)
    }
    TextMetrics {
        id: shortMetrics
        font: label.font
        text: badge.glyphRoomText !== "" ? badge.glyphRoomText : badge.glyphText
    }

    // Only while it shows: every card has a badge, and few need the glyph. The widths above come from the metrics, not from here.
    Loader {
        anchors.centerIn: parent
        anchors.horizontalCenterOffset: badge.edge / 2
        active: !badge.wordsShown
        sourceComponent: Row {
            spacing: Theme.spaceXxs * badge.u

            Icon {
                objectName: "badgeGlyph"
                anchors.verticalCenter: parent.verticalCenter
                u: badge.u
                size: Theme.typeMicro
                name: badge.glyph
                color: badge.tone
            }
            Text {
                objectName: "badgeGlyphText"
                anchors.verticalCenter: parent.verticalCenter
                visible: badge.shortShown
                textFormat: Text.PlainText
                text: badge.glyphText
                color: badge.tone
                font: label.font
            }
        }
    }

    Text {
        id: label
        anchors.centerIn: parent
        anchors.horizontalCenterOffset: badge.edge / 2
        textFormat: Text.PlainText
        objectName: "badgeLabel"
        visible: badge.wordsShown
        width: Math.min(implicitWidth, Math.ceil(badge.width - badge.around))
        elide: Text.ElideRight
        text: CapsText.upper(badge.text, badge.properName)
        color: badge.tone
        font.pixelSize: Theme.typeMicro * badge.u
        font.weight: Theme.weightDemiBold
    }
}
