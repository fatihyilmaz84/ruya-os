.pragma library

// A second admin for a test (RUY-2310): Sam (p3, else a guest without a PIN) becomes an admin with the PIN 5678, after
// Player One in the list. `remove` in the test file's cleanup() gives the seeded profiles back, also after a failure (it
// does nothing when none was added). `tc` is the test's TestCase, `Profiles` the singleton (a library sees none itself).
let added = false

function add(tc, Profiles) {
    added = true
    Profiles.mockSetRole("p3", "admin")
    Profiles.setPin("p3", "", "5678")
    tc.tryVerify(() => Profiles.profiles.some(p => p.id === "p3" && p.role === "admin" && p.hasPin), 2000, "a second admin")
}

function remove(tc, Profiles) {
    if (!added)
        return
    added = false
    Profiles.resetMockForTests("seeded")
    tc.tryVerify(() => Profiles.profiles.some(p => p.id === "p3" && p.role === "guest" && !p.hasPin), 2000, "one admin again")
}

// On a pad that asks whose PIN it will be: the second row, then the keys, which have the focus.
function chooseSecond(tc, pad) {
    const row = id => tc.findChild(pad, "pinAdmin_" + id)
    tc.tryVerify(() => pad.shown && pad.choosing && row("p1") !== null && row("p1").activeFocus, 2000, "whose PIN, on the first admin")
    tc.compare(tc.findChild(pad, "pinAdmins").count, 2)
    tc.keyClick(Qt.Key_Down)
    tc.verify(row("p3").activeFocus, "the second admin's row")
    tc.keyClick(Qt.Key_Return)
    tc.verify(!pad.choosing)
    tc.verify(tc.findChild(pad, "pinKeys").activeFocus, "the keys have the focus")
    tc.compare(tc.findChild(pad, "pinTitle").text, "Enter Sam's PIN")
}
