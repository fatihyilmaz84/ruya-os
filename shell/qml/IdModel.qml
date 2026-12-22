import QtQuick

// The ids of a list as a model that follows the list (RUY-1881): `sync(ids)` removes what left, inserts what came and moves
// what changed its place, so a view keeps the delegates of the ids that stay, with their focus, state and scroll place. A
// JS array as a model builds every delegate again on each change. The rows hold `itemId` only; a delegate reads its data by
// the id.
ListModel {
    id: model

    function indexOf(id, from) {
        for (let i = from ?? 0; i < count; ++i) {
            if (get(i).itemId === id)
                return i
        }
        return -1
    }

    function sync(ids) {
        for (let i = count - 1; i >= 0; --i) {
            if (!ids.includes(get(i).itemId))
                remove(i)
        }
        for (let i = 0; i < ids.length; ++i) {
            const at = indexOf(ids[i], i)
            if (at < 0)
                insert(i, { itemId: ids[i] })
            else if (at > i)
                move(at, i, 1)
        }
        if (count > ids.length)             // an id that stood here more often than it does now
            remove(ids.length, count - ids.length)
    }
}
