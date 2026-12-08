.pragma library

// Makes a ListModel say `wanted` (RUY-1409): the one place a page keeps its model in step with a list, so a delegate
// (and the focus on it) outlives an update. `same(have, want)` says two rows are the same item (a job and its kind, an
// entry by its id). Rows that are there move to their place and are updated, new ones are inserted, the rest go. A
// role is written only when it changed: a role a DelegateChooser reads, written again, would make a new delegate. Every
// row names every role every time (a ListModel takes its roles from what it is given).
function patch(model, wanted, same) {
    for (let i = 0; i < wanted.length; ++i) {
        const want = wanted[i]
        let at = -1
        for (let k = i; k < model.count; ++k) {
            if (same(model.get(k), want)) {
                at = k
                break
            }
        }
        if (at < 0) {
            model.insert(i, want)
            continue
        }
        if (at !== i)
            model.move(at, i, 1)
        const have = model.get(i)
        for (const role of Object.keys(want)) {
            if (have[role] !== want[role])
                model.setProperty(i, role, want[role])
        }
    }
    while (model.count > wanted.length)
        model.remove(model.count - 1)
}
