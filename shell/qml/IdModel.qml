import QtQuick

// The ids of a list as a model that follows the list (RUY-1881): `sync(ids)` removes what left, inserts what came and moves
// what changed its place, so a view keeps the delegates of the ids that stay, with their focus, state and scroll place. A
// JS array as a model builds every delegate again on each change. The rows hold `itemId` only; a delegate reads its data by
// the id.
ListModel {
    id: model

    function indexOf(id) {
        for (let i = 0; i < count; ++i) {
            if (get(i).itemId === id)
                return i
        }
        return -1
    }

    // Works on a copy of the ids in an array, not on `get()`: a library of 2,000 games in another order is one call here.
    function sync(ids) {
        const wanted = new Set(ids)
        const here = []
        for (let i = 0; i < count; ++i)
            here.push(get(i).itemId)
        for (let i = here.length - 1; i >= 0; --i) {
            if (!wanted.has(here[i])) {
                remove(i)
                here.splice(i, 1)
            }
        }
        const kept = new Set(here)
        for (let i = 0; i < ids.length; ++i) {
            if (here[i] === ids[i])
                continue
            const at = kept.has(ids[i]) ? here.indexOf(ids[i], i) : -1
            if (at < 0) {
                insert(i, { itemId: ids[i] })
            } else {
                move(at, i, 1)
                here.splice(at, 1)
            }
            here.splice(i, 0, ids[i])
        }
        if (count > ids.length)             // an id that stood here more often than it does now
            remove(ids.length, count - ids.length)
    }
}
