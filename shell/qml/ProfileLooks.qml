pragma Singleton
import QtQuick
import RuyaShell

// How a person can look (04 §5.19), as the screens that show or change it read it: the avatars with the letter
// first, and one avatar or colour by the id a profile stores. An id nobody knows is the letter, or the first colour.
QtObject {
    readonly property var avatars: [{ id: "", name: qsTr("Your letter"), picture: "" }].concat(Profiles.avatars)

    function avatar(id) {
        return avatars.find(a => a.id === id) ?? avatars[0]
    }
    function color(id) {
        return Profiles.colors.find(c => c.id === id) ?? Profiles.colors[0]
    }
}
