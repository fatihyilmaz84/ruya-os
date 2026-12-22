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

// The different words of it, in order: no empty texts, no icon glyphs (one private-use character), and a button's label once
// (the button and the text it draws both hold it). For a block that may hold these words and no others.
function wordsIn(item) {
    const glyph = t => t.length === 1 && t.charCodeAt(0) >= 0xe000 && t.charCodeAt(0) <= 0xf8ff
    return textsIn(item).filter((t, i, all) => t !== "" && !glyph(t) && all.indexOf(t) === i)
}
