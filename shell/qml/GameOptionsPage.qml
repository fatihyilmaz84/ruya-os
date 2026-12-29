pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// A game's options (RUY-1415, RUY-1684; 04 §5.6, the RUY-838 comment "Design: Play with"; 02 §1.8): a Settings sub-page
// like CompatibilityPage, opened with params { id } (a Library item id) by the game page's gear and by the card's
// Options menu ("App options"), for every item GameOptions.has(): its rows are GameOptions' rules.
//  - Play with (which program or copy starts the game); Accept opens the picker (PlayWithPicker, built on its first
//    opening):
//     - a ROM game: which app; value and detail follow Library1's answer (PlayWithState). No candidate: "None
//       installed" with a note, and Accept opens the Store's apps that play the game's system (the "storeSystem"
//       page, RUY-1685), as the picker's "Find more apps in the Store" does. Two Library1 calls (PlayWith and
//       PlayWithCandidates) when the page opens, asked again after a stored choice.
//     - a game with two or more installations: which one Play uses (InstallationChoice), read from Library.items (no
//       call). While any of its installations runs or closes the row is dimmed and Accept says why: the game must not
//       change under a running instance (the Shell's rule, read through Page.itemRunState); the hint bar then names
//       no A (a dimmed row shows Back only, ControlState.resolveHints, ADR-054).
//  - Compatibility (a .play game Play starts from its .play copy, with a runner or a refusal): the stored runner
//    choice's word (one Library1 RunnerChoice call while the row shows); Accept opens the Compatibility page.
//  - Controller in this game (GameOptions.controller, RUY-2303): Automatic, Match my controller or Xbox, for the
//    signed-in profile (ControllerChoice: its note says what the game sees and why). Stored at once; a running game
//    keeps the pads it started with. An emulator's or a launcher's row counts for everything it starts and is
//    called "Controller in its games". A ROM has none: a line says on which app's page it is set.
//  - Buttons and sticks (GameOptions.controlsItem, RUY-2454): the Controls in games pages for this game alone, or for
//    an emulator or a launcher and what it runs. Its value is for the controller in the player's hand
//    (GameControls.padInHand). One ListProfiles when the page opens.
// Back (or Left) returns to the page below, whose focus is back on the button that opened this one (from the Store or
// the Compatibility page, on the row that opened it). The same when the item stops qualifying while the page is open
// (`noRows`: it has no row left): the page goes back by itself (RUY-1711).
Page {
    id: page

    shadeOnBand: true

    readonly property string itemId: String((params ?? {}).id ?? "")
    readonly property var item: Library.items.find(i => i.id === page.itemId) ?? ({})
    // The name; an item the Library no longer lists keeps the last one seen.
    property string lastTitle: ""
    readonly property string itemTitle: item.title ?? ""
    onItemTitleChanged: if (itemTitle !== "") lastTitle = itemTitle
    title: itemTitle !== "" ? itemTitle : lastTitle

    readonly property bool isRom: InstallationText.romOf(item) !== ""
    // Play with chooses an installation (a game installed twice or more; a ROM chooses its app instead).
    readonly property bool chooseInstallation: !isRom && GameOptions.playWith(item)
    readonly property bool compatShown: GameOptions.compatibility(item)
    readonly property var installationList: item.installations ?? []

    // The item stops qualifying while the page is open (the Library no longer lists it, the launcher resolves no runner
    // for it any more, an installation went): no row is left, so the page goes back to the game page itself (RUY-1711;
    // the gear is gone there too), never a blank page with only Back. Asked once, and only while this page is on top
    // (the shell's Back closes the top page, and a page covered by another is `enabled: false`, as AppDetailPage's
    // closeWhenShown): a page below another one asks when it is uncovered. Only a page that had a row leaves: one
    // opened for an item that has none (no caller does) is left as it is.
    readonly property bool noRows: !GameOptions.has(item)
    property bool hadRows: false
    property bool leaving: false
    onNoRowsChanged: {
        if (!noRows)
            hadRows = true
        Qt.callLater(page.leaveWhenEmpty)
    }
    onEnabledChanged: Qt.callLater(page.leaveWhenEmpty)
    onBackRequested: leaving = true
    function leaveWhenEmpty() {
        if (noRows && hadRows && enabled && !leaving)
            backRequested()
    }

    readonly property PlayWithState playWith: PlayWithState {
        itemId: page.isRom ? InstallationText.romOf(page.item) : ""
        systemName: page.item.romSystemName ?? ""
    }
    readonly property InstallationChoice installation: InstallationChoice {
        itemId: page.chooseInstallation ? page.itemId : ""
    }
    // The picker's source: the ROM's apps or the game's installations.
    readonly property PlayWithSource choice: isRom ? playWith : installation

    // An installation of the game runs or closes: Play with cannot change it now.
    readonly property bool gameBusy: chooseInstallation && itemRunState !== null && itemRunState(itemId) !== ""

    // The picker has something to list.
    readonly property bool canPick: isRom ? playWith.state !== "loading" && playWith.state !== "failed" && playWith.candidates.length > 0
                                          : chooseInstallation
    // The game's ROM system (a systems.toml id): what the Store is filtered by.
    readonly property string system: page.item.romSystem ?? ""
    // Nothing installed plays the game: Accept finds an app in the Store.
    readonly property bool canFind: isRom && playWith.state === "none" && system !== ""

    // The stored runner choice ("" until Library1 answered); asked when the row shows and whenever it changes.
    property string runnerChoice: ""
    function askRunnerChoice() {
        runnerChoice = ""
        if (compatShown)
            Library.runnerChoice(itemId)
    }
    onCompatShownChanged: askRunnerChoice()
    Connections {
        target: Library
        function onProfileChanged() { page.askRunnerChoice() }
        function onRunnerChoiceAnswered(id, status, choice) {
            if (id === page.itemId)
                page.runnerChoice = status === "ok" ? choice : ""
        }
        function onRunnerChoiceChanged(id, choice) {
            if (id === page.itemId)
                page.runnerChoice = choice
        }
    }

    readonly property ControllerChoice controller: ControllerChoice {
        item: GameOptions.controller(page.item) ? page.item : null
        runPads: appId !== "" && page.appRunPads !== null ? page.appRunPads(appId) : ""
    }

    // Buttons and sticks: the item ("" no row), and for a ROM the app Play starts it with ("" while Library1 has not
    // answered, or nothing is chosen).
    readonly property string controlsItem: GameOptions.controlsItem(item)
    readonly property string romApp: isRom ? playWith.currentApp : ""
    readonly property string romAppName: romApp !== "" ? playWith.nameOf(romApp) : ""
    readonly property bool controlsFailed: GameControls.listState === "failed"
    onControlsItemChanged: Qt.callLater(page.listControls)
    // The list has every item; a page over this one asks for itself.
    property bool controlsListed: false
    function listControls() {
        if (controlsItem === "" || controlsListed || !enabled)
            return
        controlsListed = true
        GameControls.list()
    }

    Component.onCompleted: {
        if (lastTitle === "")
            lastTitle = itemTitle
        Qt.callLater(page.listControls)
        playWith.load()
        askRunnerChoice()
        hadRows = !noRows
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
            visible: page.isRom || page.chooseInstallation
            // A row that opens the picker, or the Store when nothing is installed; else (loading, failed) a fact.
            kind: page.canPick || page.canFind ? "page" : "info"
            dimmed: page.gameBusy
            label: qsTr("Play with")
            value: page.isRom ? page.playWith.value : InstallationText.label(InstallationText.preferredOf(page.installationList) ?? {})
            detail: page.isRom ? page.playWith.detail
                  : qsTr("%n installations", "App options: how many installations the game has", page.installationList.length)
            hints: page.canPick ? [{ action: "accept", text: qsTr("Change") }, { action: "back", text: qsTr("Back") }]
                 : page.canFind ? [{ action: "accept", text: qsTr("Open") }, { action: "back", text: qsTr("Back") }]
                 : page.backOnlyHints
            onActivated: {
                if (page.gameBusy) {
                    Sfx.error()
                    Notifications.show(qsTr("Close the game to change this"), "info")
                } else if (page.canFind) {
                    page.openStore()
                } else {
                    page.openPicker()
                }
            }
        }
        SettingNote {
            objectName: "playWithNote"
            u: page.u
            visible: page.isRom && page.playWith.state === "none"
            text: qsTr("Install an app that plays %1 games to play this one.").arg(page.playWith.systemName)
        }
        SettingNote {
            objectName: "playWithError"
            u: page.u
            visible: page.isRom && page.playWith.state === "failed"
            text: qsTr("Play with can't be read right now.")
            color: Theme.errorText
        }
        SettingRow {
            objectName: "playWithRetry"
            kind: "action"
            u: page.u
            visible: page.isRom && page.playWith.state === "failed"
            label: qsTr("Try again")
            onActivated: page.playWith.load()
        }

        // How the .play copy runs (RUY-905): the Compatibility page, below Play with (lead decision of 2026-12-11).
        SettingRow {
            objectName: "gameCompatRow"
            u: page.u
            visible: page.compatShown
            kind: "page"
            label: qsTr("Compatibility")
            value: page.runnerChoice !== "" ? RunnerText.choiceWord(page.runnerChoice) : ""
            onActivated: page.openRequested("playCompatibility", ({ id: page.itemId }))
        }

        // Which controller the game sees (RUY-2303).
        ChoiceRow {
            id: controllerRow
            objectName: "gameControllerRow"
            u: page.u
            visible: page.controller.itemId !== ""
            dimmed: page.controller.failed
            label: page.controller.label
            options: page.controller.options
            onEdited: value => {
                if (!page.controller.store(value))
                    controllerRow.value = page.controller.value     // one store at a time: the row shows what holds
            }
            onBlocked: {                                            // dimmed: A says why, and asks again
                Sfx.back()
                Notifications.show(qsTr("Controller: the library isn't responding"), "warning")
                page.controller.ask()
            }
        }
        // The row shows the choice again after its own step (a refused store goes back).
        Binding {
            target: controllerRow
            property: "value"
            value: page.controller.failed ? "" : page.controller.value
        }
        SettingNote {
            objectName: "gameControllerNote"
            u: page.u
            visible: controllerRow.visible && text !== ""
            text: page.controller.note
        }
        SettingNote {
            objectName: "gameControllerError"
            u: page.u
            visible: controllerRow.visible && text !== ""
            text: page.controller.error
            color: Theme.errorText
        }
        SettingNote {
            objectName: "romControllerNote"
            u: page.u
            visible: page.romApp !== ""
            text: qsTr("What kind of controller this game sees is set on %1's page.").arg(page.romAppName)
        }

        // The game's own buttons and sticks (RUY-2454).
        SettingRow {
            objectName: "gameControlsRow"
            u: page.u
            visible: page.controlsItem !== ""
            kind: "page"
            dimmed: page.controlsFailed
            label: qsTr("Buttons and sticks")
            value: page.controlsFailed ? qsTr("Not available")
                 : GameControls.listState !== "ok" || (page.isRom && !page.playWith.ready) ? ""
                 : GameControls.valueText(GameControls.padInHand, page.controlsItem, page.romApp, page.romAppName)
            onActivated: {
                if (page.controlsFailed) {                          // A says why, and asks again
                    Sfx.back()
                    Notifications.show(qsTr("Controllers can't be read right now"), "warning")
                    GameControls.list()
                    return
                }
                page.openRequested("controls", ({ id: GameControls.padInHand?.id ?? "", item: page.controlsItem,
                                                  app: page.romApp, appName: page.romAppName, title: page.title,
                                                  runsGames: page.item.runsGames === true }))
            }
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
                source: page.choice
                gameTitle: page.title
                storeSystem: page.isRom ? page.system : ""
                onStoreRequested: page.openStore()
            }
        }
    }
    readonly property PlayWithPicker picker: pickerSlot.item as PlayWithPicker

    // The Store's apps that play the game's system, pushed over this page (Back returns here, on Play with).
    function openStore() {
        if (page.system === "")
            return
        page.openRequested("storeSystem", { system: page.system, systemName: page.playWith.systemName })
    }

    function openPicker() {
        if (!canPick)
            return
        pickerSlot.active = true
        picker?.open()
    }
}
