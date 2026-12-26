pragma Singleton
import QtQuick
import RuyaShell

// The words of the game page (02 §1.8): a Store record's source, controller support, age rating and categories, a day, and what
// a status word of the Store or Play means to the player. Every function that returns words reads `language`, so a binding that
// calls one follows a change of the UI language.
QtObject {
    id: root

    readonly property string language: DeviceSettings.language

    function sourceText(source) {
        if (language === undefined)
            return ""
        return source === "official" ? qsTr("Official") : source === "developer" ? qsTr("Developer") : qsTr("Community")
    }

    function controllerText(level) {
        if (language === undefined)
            return ""
        return level === "full" ? qsTr("Full controller support")
             : level === "partial" ? qsTr("Partial controller support")
             : qsTr("Needs a keyboard or mouse")
    }

    function ageText(rating) {
        if (language === undefined)
            return ""
        // No rating in the metadata is not "all ages": the contract sends an empty rating.
        return rating === "all" ? qsTr("All ages") : !rating ? qsTr("Not rated") : qsTr("Ages %1").arg(rating)
    }

    // The words for a Freedesktop category; "" for one we do not show.
    function categoryText(id) {
        if (language === undefined)
            return ""
        switch (id) {
        case "ActionGame": return qsTr("Action")
        case "AdventureGame": return qsTr("Adventure")
        case "ArcadeGame": return qsTr("Arcade")
        case "BoardGame": return qsTr("Board")
        case "CardGame": return qsTr("Card")
        case "LogicGame": return qsTr("Puzzle")
        case "RolePlaying": return qsTr("Role-playing")
        case "Shooter": return qsTr("Shooter")
        case "Simulation": return qsTr("Simulation")
        case "SportsGame": return qsTr("Sports")
        case "StrategyGame": return qsTr("Strategy")
        case "AudioVideo": return qsTr("Audio & video")
        case "Player": return qsTr("Player")
        case "Education": return qsTr("Education")
        case "Network": return qsTr("Internet")
        case "Utility": return qsTr("Utilities")
        }
        return ""
    }

    function dayText(unix) {
        if (language === undefined)
            return ""
        const iso = TimeZone.formatIsoDate(unix * 1000)
        const ago = Usage.daysAgo(iso)
        return ago < 0 || ago > 6 ? Qt.locale(DeviceSettings.language).toString(new Date(iso + "T12:00:00"), "d MMM yyyy")
                                  : DurationText.dayWord(ago, iso)
    }

    // When the game was last played, or the app used, as a part of the header's facts line.
    function lastPlayed(unix, isApp) {
        if (language === undefined)
            return ""
        const iso = TimeZone.formatIsoDate(unix * 1000)
        const ago = Usage.daysAgo(iso)
        if (ago === 0)
            return isApp ? qsTr("Last used today") : qsTr("Last played today")
        if (ago === 1)
            return isApp ? qsTr("Last used yesterday") : qsTr("Last played yesterday")
        if (ago > 1 && ago < 7)
            return isApp ? qsTr("Last used %n days ago", "", ago) : qsTr("Last played %n days ago", "", ago)
        const date = Qt.locale(language).toString(new Date(iso + "T12:00:00"), "d MMM yyyy")
        return isApp ? qsTr("Last used %1").arg(date) : qsTr("Last played %1").arg(date)
    }

    // What a job is doing, by its record's phase: every word Store1 and Play1 list for it (`jobPhases` in the tests reads both contracts);
    // "" is a job that waits. Play's steps are told in full on the package's own page (PlayCopy.phaseWords); a button has room for one word.
    function jobPhase(phase) {
        if (language === undefined)
            return ""
        switch (phase) {
        case "": return qsTr("Waiting…")
        case "download": return qsTr("Downloading…")
        case "staging": return qsTr("Copying…")
        case "verifying":
        case "vetting-art": return qsTr("Checking…")
        case "install":
        case "committing":
        case "installing": return qsTr("Installing…")
        case "update": return qsTr("Updating…")
        case "remove":
        case "removing": return qsTr("Removing…")
        }
        return qsTr("Working…")
    }

    // `installed`: whether the app is on the console, where the words differ (a refused update leaves the version there running).
    // `reason`: the job record's; "override-full" is not its maker's to fix.
    function describe(status, installed, reason) {
        if (language === undefined)
            return ""
        switch (status) {
        case "network": return qsTr("No network connection. Check it and try again.")
        case "signature": return qsTr("This app could not be verified, so it was not installed.")
        case "missing-runtime": return qsTr("A part this app needs could not be found.")
        case "disk-full": return qsTr("There is not enough space on this device.")
        // Nothing the player does here helps (Store1 `refused`): no "try again".
        case "refused": return installed ? qsTr("This update can't be installed: it asks for folder access that isn't allowed. The version you have keeps working.")
                                         : reason === "override-full" ? qsTr("RuyaOS can't install this app: it asks for folder access that isn't allowed.")
                                         : qsTr("RuyaOS can't install this app: it asks for folder access that isn't allowed. Only its maker can fix this.")
        // The app asks for more than the page was told, or an admin approved (Store1 "Approval"); the page has read it again.
        case "forbidden": return qsTr("This app asks for more now. Check what it can do, then try again.")
        case "permissions-unknown": return qsTr("What this app may do can't be read right now. Try again with an admin's PIN, or later.")
        case "busy": return qsTr("Another change is running. Try again in a moment.")
        case "incompatible": return qsTr("Needs a newer RuyaOS")
        case "play-managed": return qsTr("This game is managed by the Play service, not the Store.")
        // Play refused the removal at its point of no return: the game runs (05 §7.3, RUY-1265).
        case "app-running": return PlayCopy.jobStatusText(status, "", "remove")
        }
        return qsTr("Something went wrong. You can try again.")
    }
}
