pragma Singleton
import QtQuick

// A translated sentence with two names in it (RUY-2009, from WhosPlaying). `.arg(a).arg(b)` puts `b` into a "%1" that is
// part of `a`: a game, a profile or a drive may be called that.
QtObject {
    // "%1 ... %2" filled in one pass, so a name with "%2" in it stays a name.
    function fill(template, one, two) {
        return template.replace(/%([12])/g, (m, n) => n === "1" ? one : two)
    }
}
