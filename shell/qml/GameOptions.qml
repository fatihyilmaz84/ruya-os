pragma Singleton
import QtQuick
import RuyaShell

// Which rows a game's options page has (RUY-1684, 04 §5.6, 02 §1.8), and so whether it has one at all: the one rule
// the game page's gear, the card's Options menu ("App options") and the rows of GameOptionsPage read. Each takes a
// Library item (Library.items' record) and reads only its keys and the Library facade: no call.
QtObject {
    // Play with: a ROM game (which app starts it, RUY-1415), or a game with two or more installations (which one Play
    // uses, RUY-137).
    function playWith(item) {
        return InstallationText.romOf(item) !== "" || (item?.installations ?? []).length >= 2
    }

    // Compatibility (RUY-905): the installation Play uses is a .play app (CompatibilityPage resolves the app with
    // Library.sessionAppId, the preferred installation) that the launcher resolves a runner for, or refuses one; a
    // native .play game has neither.
    function compatibility(item) {
        if ((item?.id ?? "") === "" || !Play.isPlayApp(Library.sessionAppId(item.id)))
            return false
        return (item.playRunner ?? "") !== "" || (item.playResolveError ?? "") !== "" || (item.playResolveCode ?? "") !== ""
    }

    // Controller in this game (RUY-2303): Library1 keeps a choice for the app Play starts, and says so in the item. It
    // does not for Steam and its games, a ROM (its emulator has the choice), the console's own apps and an app that is
    // no game.
    function controller(item) {
        return item?.controllerChoice === true
    }

    // Buttons and sticks (RUY-2454): the item whose controls the player sets there, "rom:<entry id>" or "flatpak:<app
    // id>" of the installation Play starts (what the input service is told of the run), "" for one that has none of its
    // own: Steam and its games, a plain app, the console's own apps. Both kinds have a row above, so `has` is the same.
    function controlsItem(item) {
        const rom = InstallationText.romOf(item)
        return rom !== "" ? rom : controller(item) ? "flatpak:" + Library.sessionAppId(item.id) : ""
    }

    // The page has at least one row.
    function has(item) {
        return playWith(item) || compatibility(item) || controller(item)
    }
}
