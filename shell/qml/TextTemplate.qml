pragma Singleton
import QtQuick

// Sentences with names in them. One with two (`fill`) (RUY-2009, from WhosPlaying). `.arg(a).arg(b)` puts `b` into a "%1" that is
// part of `a`: a game, a profile or a drive may be called that.
QtObject {
    // "%1 ... %2" filled in one pass, so a name with "%2" in it stays a name.
    function fill(template, one, two) {
        return template.replace(/%([12])/g, (m, n) => n === "1" ? one : two)
    }
    // The first three of `list`, then how many more there are of `count`.
    function names(list, count) {
        const shown = list.slice(0, 3)
        const more = count - shown.length
        return more > 0 ? qsTr("%1 and %n more", "Names of games, and how many are left out", more).replace("%1", () => shown.join(", ")) : shown.join(", ")
    }
}
