import QtQuick
import RuyaShell

// What a card shows of a Library item (RUY-1954): its record's title and its state pills. One rule for every surface that
// lists Library items, whichever card it draws; a delegate holds one, sets its `itemId` and gives it to the card (`facts`).
CardFacts {
    id: state

    // The Shell's function (itemId) -> "running" | "closing" | "" (Shell.itemRunState).
    property var runState: null

    // Reads the list as well, so a card that stays follows its record.
    readonly property var entry: Library.items.length > 0 ? Library.item(itemId) : ({})
    readonly property string runStateNow: runState ? runState(itemId) : ""

    title: entry.title ?? ""
    region: entry.romRegion ?? ""
    running: runStateNow === "running"
    closing: runStateNow === "closing"
    // Its files are absent (a ROM game, RUY-144), or the player's copy a port plays is (RUY-1986).
    unavailable: InstallationText.unavailable(entry) || PortCopy.copyAbsent(itemId)
    needsCopy: PortCopy.needsCopy(itemId)
    // The drive its files are on, while that is why the pill says Unavailable (04 §5.18): the card's `detail`.
    readonly property string driveLine: running || closing ? "" : InstallationText.awayLine(entry)
    readonly property string driveTail: driveLine === "" ? "" : InstallationText.awayTail(entry)
    art: entry.art ?? null
    game: entry.kind === "game"
}
