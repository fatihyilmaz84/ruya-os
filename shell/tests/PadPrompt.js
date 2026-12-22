.pragma library

// A pad with no player that connects while a profile is signed in asks "Who's playing?" (RUY-122): the prompt opens a moment
// after the pad is listed and takes the focus, over whatever is open. A test that adds such a pad for something else answers it
// as a player does, with Not now, before it goes on; else the prompt opens over a later step (RUY-2084).
// `tc` is the test's TestCase (it has the shell, findChild, keyClick, tryVerify).
function notNow(tc) {
    const prompt = tc.findChild(tc.shell, "whosPlaying")
    tc.tryVerify(() => prompt.shown, 3000, "the new pad asks who plays")
    tc.keyClick(Qt.Key_Escape)
    tc.tryVerify(() => !prompt.shown, 3000, "Not now closes it")
}
