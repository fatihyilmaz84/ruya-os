pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// A game's options (RUY-1415, 04 §5.6, the RUY-838 comment "Design: Play with"; 02 §1.8): a Settings sub-page like
// CompatibilityPage, opened with params { id } (a Library item id) by the game page's gear and by the card's Options
// menu ("Game options"). Built for a ROM game: one row, Play with (which app starts the game), whose value and detail
// follow Library1's answer (PlayWithState); Accept opens the picker (PlayWithPicker), built on its first opening. No
// candidate: the row is a fact ("None installed") with a note; the Store link comes with PW-3d. The page opens with
// two Library1 calls (PlayWith and PlayWithCandidates) and asks them again after a stored choice. Back (or Left)
// returns to the page below, whose focus is back on the button that opened this one.
Page {
    id: page

    readonly property string itemId: String((params ?? {}).id ?? "")
    readonly property var item: Library.items.find(i => i.id === page.itemId) ?? ({})
    // The name; an item the Library no longer lists keeps the last one seen.
    property string lastTitle: ""
    readonly property string itemTitle: item.title ?? ""
    onItemTitleChanged: if (itemTitle !== "") lastTitle = itemTitle
    title: itemTitle !== "" ? itemTitle : lastTitle

    readonly property PlayWithState playWith: PlayWithState {
        itemId: page.itemId
        systemName: page.item.romSystemName ?? ""
    }
    // The picker has something to list.
    readonly property bool canPick: playWith.state !== "loading" && playWith.state !== "failed" && playWith.candidates.length > 0

    Component.onCompleted: {
        if (lastTitle === "")
            lastTitle = itemTitle
        playWith.load()
    }

    hints: body.hints

    SettingsPane {
        id: body
        objectName: "gameOptionsBody"
        anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
        width: Math.min(parent.width, 1100 * page.u)
        u: page.u
        focus: true
        onExitRequested: page.backRequested()

        SettingRow {
            id: playWithRow
            objectName: "playWithRow"
            u: page.u
            // A row that opens the picker; with nothing to pick it states the fact.
            kind: page.canPick ? "page" : "info"
            label: qsTr("Play with")
            value: page.playWith.value
            detail: page.playWith.detail
            hints: page.canPick ? [{ action: "accept", text: qsTr("Change") }, { action: "back", text: qsTr("Back") }]
                                : page.backOnlyHints
            onActivated: page.openPicker()
        }
        SettingNote {
            objectName: "playWithNote"
            u: page.u
            visible: page.playWith.state === "none"
            text: qsTr("Install an app that plays %1 games to play this one.").arg(page.playWith.systemName)
        }
        SettingNote {
            objectName: "playWithError"
            u: page.u
            visible: page.playWith.state === "failed"
            text: qsTr("Play with can't be read right now.")
            color: Theme.errorText
        }
        SettingRow {
            objectName: "playWithRetry"
            kind: "action"
            u: page.u
            visible: page.playWith.state === "failed"
            label: qsTr("Try again")
            onActivated: page.playWith.load()
        }
    }

    // The picker, in the modal layer and built on its first opening (PATTERNS.md, "Modals from pages").
    Loader {
        id: pickerSlot
        parent: page.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: false
        sourceComponent: Component {
            PlayWithPicker {
                objectName: "playWithPicker"
                u: page.u
                source: page.playWith
                gameTitle: page.title
            }
        }
    }
    readonly property PlayWithPicker picker: pickerSlot.item as PlayWithPicker

    function openPicker() {
        if (!canPick)
            return
        pickerSlot.active = true
        picker?.open()
    }
}
