pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// A list of linked games on the game page (04 §5.10): a port's Your copy (the ROM entries it plays), or a ROM entry's Games
// that use this copy (its ports). A heading and one GameLinkRow each; Accept opens that game's page.
//
//   keys                the linked games' item ids, "|" separated ("" for none: the owner hides the block)
//   rowPrefix           the rows' objectName, before the id
//   note                a sentence in place of the rows while there are none: a stop, so that it can be scrolled to
//   lineOf, tailOf, pictureOf, unavailableOf   functions (item) -> the row's texts, art and badge
GlideBlock {
    id: links

    property string keys
    property string note
    property string rowPrefix
    readonly property alias noteItem: noteBlock
    property var lineOf: item => ""
    property var tailOf: item => ""
    property var pictureOf: item => ""
    property var unavailableOf: item => false

    signal openRequested(string itemId)
    signal rowFocused(Item row)

    // The rows of focus stops.
    function stopRows() {
        const rows = note !== "" ? [[noteBlock]] : []
        for (let i = 0; i < repeater.count; ++i)
            rows.push([repeater.itemAt(i)])
        return rows
    }

    width: 852 * u // token-ok: the link rows' width, 04 §5.10

    SettingControl {
        id: noteBlock
        objectName: links.rowPrefix + "note"
        visible: links.note !== ""
        width: parent.width
        height: noteText.height + 2 * Theme.spaceM * links.u
        u: links.u
        label: links.note
        labelVisible: false
        flat: true
        cornerRadius: Theme.radiusL * links.u
        hintKind: "info"
        onActiveFocusChanged: if (activeFocus) links.rowFocused(noteBlock)

        Text {
            id: noteText
            objectName: "copyNoteText"
            x: Theme.spaceL * links.u
            y: Theme.spaceM * links.u
            width: parent.width - 2 * Theme.spaceL * links.u
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            text: links.note
            color: Theme.text
            font.pixelSize: Theme.typeBody * links.u
        }
    }

    Repeater {
        id: repeater
        // Keys, so the model never changes with the library's other news.
        model: links.keys !== "" ? links.keys.split("|") : []

        delegate: GameLinkRow {
            id: row
            required property string modelData
            readonly property var game: PortCopy.itemOf(modelData)
            objectName: links.rowPrefix + modelData
            hintKind: "page"
            width: links.width
            u: links.u
            itemId: modelData
            title: game.title ?? ""
            line: links.lineOf(game)
            lineTail: links.tailOf(game)
            picture: links.pictureOf(game)
            unavailable: links.unavailableOf(game)
            onActivated: links.openRequested(modelData)
            onActiveFocusChanged: if (activeFocus) links.rowFocused(row)
        }
    }
}
