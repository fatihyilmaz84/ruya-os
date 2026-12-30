import QtQuick
import RuyaShell

// Base of a Settings page about one kept profile, opened with params { id }: ManagedProfilePage and EditProfilePage.
// It closes when the profile is gone or the signed-in person may not be here any more (`allowed`), and asks for that
// exactly once: `backRequested` closes whatever page is on top, so a page that asked twice, or asked while it is
// closing already, would close the page below as well.
Page {
    id: page

    shadeOnBand: true

    readonly property string profileId: String((params ?? {}).id ?? "")
    readonly property var profile: Profiles.profiles.find(p => p.id === profileId)
    // The last record seen: it stays while the page closes.
    property var last: ({ name: "", playerName: "", avatar: "", color: "", tint: "transparent", picture: "", role: "standard", hasPin: false })
    property bool allowed: true

    // The page is about to close by itself: whoever has something open over it closes that now.
    signal leaving()

    property bool settled: false        // not while it is made: nobody hears backRequested yet
    property bool gone: false
    onBackRequested: gone = true

    function leave() {
        if (gone)
            return
        leaving()
        gone = true
        backRequested()
    }
    function leaveIfStale() {
        if (settled && (profile === undefined || !allowed))
            leave()
    }

    onAllowedChanged: leaveIfStale()
    onProfileChanged: {
        if (profile)
            last = profile
        leaveIfStale()
    }
    Component.onCompleted: {
        if (profile)
            last = profile
        Qt.callLater(page.begin)
    }
    function begin() {
        settled = true
        leaveIfStale()
    }
}
