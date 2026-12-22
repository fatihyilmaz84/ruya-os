.pragma library

// Every text inside `item`, drawn or not, itself included: for a word that must not reach a card or a page at all
// (RUY-2023: a package's own label on the card the player gives a permission on). Assert that a text the item does have
// is in the list too, or an item that was not built yet passes.
function textsIn(item) {
    let out = typeof item.text === "string" ? [item.text] : []
    for (const c of item.children)
        out = out.concat(textsIn(c))
    return out
}
