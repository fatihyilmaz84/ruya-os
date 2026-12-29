import QtQuick

// Where the focus goes when a modal closes (TextEntry, FormSheet; internal): to the item that had it at the opening, or, when
// that has gone or cannot take it any more, to the nearest focus scope it stood in that still shows (a pane or a page, which
// then settles by itself).
QtObject {
    id: memory

    required property Item owner        // the modal
    property Item item: null
    // The focus scopes `item` stood in, from the inside out, up to the first one that holds the modal too. Kept from the
    // opening: an item that is gone has no parent to ask.
    property var scopes: []

    function holdsOwner(scope) {
        for (let p = owner.parent; p; p = p.parent) {
            if (p === scope)
                return true
        }
        return false
    }
    function canTakeFocus(target) {
        return target !== null && target.visible === true && target.enabled === true
    }

    // At the opening, before the modal takes the focus.
    function note(focused) {
        const found = []
        for (let p = focused?.parent ?? null; p && !holdsOwner(p); p = p.parent) {
            if (p.activeFocus)          // around the item with the focus, only a scope has it too
                found.push(p)
        }
        item = focused
        scopes = found
    }

    // At the closing, once the modal is hidden: who gets the focus, or null, and it is forgotten. `had`: the modal had it;
    // a scope is asked only then.
    function take(had) {
        const target = canTakeFocus(item) ? item : had ? scopes.find(s => canTakeFocus(s)) ?? null : null
        item = null
        scopes = []
        return target
    }
}
