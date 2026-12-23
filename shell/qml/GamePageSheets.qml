pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The sheets the game page opens over itself (02 §1.8), on the page's overlay and each built on its first opening: who signed a
// .play package, the import of a port's copy, the Play with picker of a ROM and the whole text of About. Each gives the focus
// back to what opened it.
Item {
    id: sheets
    visible: false

    property real u: 1
    property Item overlay: null
    required property GamePageItem about
    property GameAbout text: null           // About, whose whole text the Text sheet shows

    // The import closed and what opened it is gone.
    signal focusLost()
    // The picker stored a choice: the game may start.
    signal gameChosen()
    // The picker's Store row.
    signal storeRequested(string system, string systemName)

    function openSigner(row) { signerSheet.open(about.playInfo, row) }

    function openImport() {
        importSlot.active = true
        const sheet = importSlot.item as ImportSheet
        if (!sheet)
            return
        importReturn = Window.activeFocusItem
        sheet.shown = true
        sheet.present()
    }
    function closeImport() {
        const sheet = importSlot.item as ImportSheet
        if (sheet)
            sheet.shown = false
        const target = importReturn
        importReturn = null
        if (target && target.visible && target.enabled)
            target.forceActiveFocus()
        else
            focusLost()
    }

    function openText() {
        textSlot.active = true
        const sheet = textSlot.item as TextSheet
        sheet?.open()
    }

    function openPicker() {
        pickerSlot.active = true
        const picker = pickerSlot.item as PlayWithPicker
        picker?.open()
    }

    component Slot: Loader {
        parent: sheets.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: false
    }

    SignerSheet {
        id: signerSheet
        objectName: "detailSigner"
        parent: sheets.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        u: sheets.u
    }

    // Import from USB of a port that needs your copy (04 §5.10): the ROM door's import sheet (04 §5.6, RUY-1740), here with a
    // request of its own (`local`: nobody waits for an answer). Back or the end of the import closes it and the focus returns
    // to the button that opened it; a running import goes on.
    property Item importReturn: null
    Slot {
        id: importSlot
        sourceComponent: Component {
            ImportSheet {
                objectName: "detailImportSheet"
                u: sheets.u
                request: ({ request: "page-import", seq: 1, app: "", profile: Profiles.activeProfile, local: true })
                onEnded: sheets.closeImport()
            }
        }
    }

    // The Text sheet (04 §5).
    Slot {
        id: textSlot
        sourceComponent: Component {
            TextSheet {
                objectName: "aboutTextSheet"
                u: sheets.u
                title: sheets.about.title
                description: sheets.about.app.description ?? ""
                notesTitle: sheets.text?.notesShown ? sheets.text.notesHeading : ""
                notes: sheets.text?.notesShown ? (sheets.about.app.releaseNotes ?? "") : ""
            }
        }
    }

    // The Play with picker of a ROM (RUY-1702): Play in the choose state opens it; a stored choice starts the game, Back starts
    // nothing (the focus is back on Play), its Store row opens the Store's apps that play the system.
    Slot {
        id: pickerSlot
        sourceComponent: Component {
            PlayWithPicker {
                id: romPicker
                objectName: "detailPlayWithPicker"
                u: sheets.u
                source: sheets.about.romPlay
                gameTitle: sheets.about.title
                storeSystem: sheets.about.isRom ? (sheets.about.item.romSystem ?? "") : ""
                onChosen: sheets.gameChosen()
                onStoreRequested: sheets.storeRequested(romPicker.storeSystem, sheets.about.romPlay.systemName)
            }
        }
    }
}
