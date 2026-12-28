import QtQuick

// LB and RB in a long list of the app (04 §5.6 "The picker has two groups", §5.18 "Choose what moves"; RUY-1872, RUY-2344): the
// one rule of the system picker (RomSystemList) and of the lists that choose games (RomChoice).
//
// The first `first` rows are a group of their own; after them a group is the rows that follow each other with the same `keyOf`.
// RB goes to the first row of the next group, from the first group to the row `first`; LB to the first row of the group before,
// and from the first of them back to the top. At the ends the row stays.
QtObject {
    // What the hint bar says for the two.
    readonly property var hint: ({ actions: ["tabPrev", "tabNext"],
                                   text: qsTr("Jump", "The hint for LB and RB in a long list: to the next group or letter") })

    // The group of a name: its first letter, the digits one group.
    function initial(name) {
        const first = name.charAt(0)
        return first >= "0" && first <= "9" ? "0" : first.toLocaleUpperCase()
    }

    // Where LB (-1) and RB (1) go from row `at` of `count`.
    function target(at, dir, count, first, keyOf) {
        if (at < first)
            return dir > 0 ? Math.min(first, count - 1) : 0
        const key = keyOf(at)
        if (dir > 0) {
            for (let i = at + 1; i < count; ++i) {
                if (keyOf(i) !== key)
                    return i
            }
            return at
        }
        let i = at
        while (i > first && keyOf(i - 1) === key)
            --i
        if (i === first)
            return 0
        --i
        while (i > first && keyOf(i - 1) === keyOf(i))
            --i
        return i
    }
}
