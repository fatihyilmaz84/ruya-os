import QtQuick
import QtTest
import RuyaShell

// Capitals in the UI language (RUY-804): the initials of an app's art and a profile card
// follow Turkish, where "i" is "İ" in capitals. Badge and the Install-from-USB heading are in tst_badge / tst_installusb.
Item {
    width: 800
    height: 600

    Component {
        id: artComponent
        AppArt { appId: "x"; appName: "ilker's game"; width: 200; height: 120 }
    }
    Component {
        id: cardList
        ListView {
            width: 300
            height: 300
            model: [{ name: "ilker", kind: "profile", hasPin: false, tint: "#336699" }]
            delegate: ProfileCard { required property var modelData; person: modelData; width: 200; height: 200 }
        }
    }

    TestCase {
        name: "Caps"
        when: windowShown

        function init() { DeviceSettings.language = "en" }
        function cleanup() { DeviceSettings.language = "en" }

        function test_an_app_initial_follows_the_language() {
            const art = createTemporaryObject(artComponent, this)
            const letter = findChild(art, "artMonogram")
            compare(letter.text, "I")
            DeviceSettings.language = "tr"
            tryCompare(letter, "text", "İ")
        }

        function test_an_initial_is_a_whole_character() {
            compare(CapsText.initial("\u{1f33e} farm"), "\u{1f33e}")
            compare(CapsText.initial(""), "")
        }

        function test_a_profile_initial_follows_the_language() {
            const list = createTemporaryObject(cardList, this)
            const letter = findChild(findChild(list, "profileCardDisc"), "personInitial")
            compare(letter.text, "I")
            DeviceSettings.language = "tr"
            tryCompare(letter, "text", "İ")
        }
    }
}
