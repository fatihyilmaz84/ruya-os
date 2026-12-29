.pragma library

// The shots' guard for the discs of a person (RUY-2481). A picture is decoded off the UI thread and arrives on a later
// turn of the event loop; a fixed wait can end inside one long frame of a test window before that turn, and the shot
// then shows a person without any mark. So a shot waits for every visible disc that has a picture, and fails, naming
// them, when one does not come. grabImage draws a new frame, so a Ready picture is in it. `tc` is the TestCase.
const ready = 1             // Image.Ready, which a library does not see

// The visible discs under `item` whose picture is not there: "name, width u, file, status n".
function missing(item, found) {
    if (item.objectName === "personPicture") {
        const disc = item.parent
        if (disc.visible && !disc.guest && String(disc.picture) !== "" && item.status !== ready)
            found.push(disc.name + ", " + Math.round(disc.width) + " px, " + String(disc.picture).split("/").pop()
                       + ", status " + item.status)
    }
    for (const child of item.children)
        missing(child, found)
    return found
}

function settle(tc, root, shot) {
    const end = Date.now() + 10000
    while (missing(root, []).length > 0 && Date.now() < end)
        tc.wait(20)
    tc.compare(missing(root, []).join("; "), "", "discs without their picture in " + shot)
}
