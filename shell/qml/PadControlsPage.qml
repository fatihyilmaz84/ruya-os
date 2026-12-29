import QtQuick
import RuyaShell

// The head of a page about one pad's controls in games (Controls in games, Remap buttons, a stick; RUY-465): the pad is
// that of params { id } ("": the first connected one), and the hint bar draws its buttons (RUY-41). Rows reach the band.
//
// The controls of one game (RUY-2454, 06 §7.1) are the same pages with more params: `item`, whose they are ("" or none:
// all games); `app` and `appName`, the app that runs it when that is another one; `title`, the item's name; `runsGames`,
// an emulator or a launcher, whose controls count for what it runs. A page opened from here gets them all. There `id` ""
// is no pad: what is set is for all controllers.
Page {
    id: padPage

    shadeOnBand: true

    readonly property string padId: String((params ?? {}).id ?? "")
    readonly property string itemKey: String((params ?? {}).item ?? "")
    readonly property bool ofGame: itemKey !== ""
    readonly property string runBy: String((params ?? {}).app ?? "")
    readonly property string runByName: String((params ?? {}).appName ?? "")
    readonly property string itemTitle: String((params ?? {}).title ?? "")
    readonly property bool runsGames: (params ?? {}).runsGames === true
    readonly property var pad: GameControls.padFor(padId, itemKey)
    readonly property string family: pad ? pad.family : ""
    glyphFamily: family
    glyphConfirmMode: String(Input.confirmButtons[padId] ?? "family")

    Component.onCompleted: GameControls.show(padId, itemKey, runBy)
    // The editor is one for the shell: what lay over this page (pairing a controller) may have taken it to another pad, and
    // to all games.
    onCoveredChanged: {
        if (!covered && (GameControls.padId !== padId || GameControls.item !== itemKey || GameControls.app !== runBy
                         || GameControls.listOnly))
            GameControls.show(padId, itemKey, runBy)
    }

    // The params of a page of the same pad and game, with `more`.
    function samePlace(more) {
        return Object.assign({}, params, { id: padId }, more)
    }

    // The value of a row about `part` (GameControls.holds) that holds nothing of its own.
    function unsetText(part) {
        return ofGame ? GameControls.belowText(pad, runBy, runByName, part) : qsTr("Default")
    }
}
