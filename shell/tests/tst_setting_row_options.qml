import QtQuick
import QtTest
import RuyaShell

// A Settings row that has an Options menu (RUY-1176, 02 section 1.7, 04 section 5): `hasOptions` (A acts on release,
// holding A for longPressMs or Start asks for the menu, the Hold ring at the row's right end) and `acceptOpensOptions`
// (A asks for it on press, no hold and no ring). The row only asks (`optionsRequested`); the pane and the Shell
// open the menu (tst_bluetooth). A row without a menu keeps acting on the press and lets Start bubble.
Item {
    id: host
    width: 800
    height: 600

    property int menuKeys: 0

    SettingsPane {
        id: pane
        objectName: "pane"
        anchors.fill: parent
        u: 1

        SettingRow {
            id: plain
            objectName: "plain"
            kind: "item"
            label: "Plain"
        }
        SettingRow {
            id: withMenu
            objectName: "withMenu"
            kind: "item"
            label: "Main action"
            value: "Saved"
            hasOptions: true
        }
        SettingRow {
            id: opensMenu
            objectName: "opensMenu"
            kind: "item"
            label: "Several actions"
            hasOptions: true
            acceptOpensOptions: true
        }
        SettingRow {
            id: verbed
            objectName: "verbed"
            kind: "item"
            label: "Named verb"
            hasOptions: true
            acceptVerb: "Connect"
        }
        SettingRow {
            id: inUse
            objectName: "inUse"
            kind: "item"
            label: "The one in use, with a name that is far too long to stay whole beside what it says"
            value: "Connected"
            current: true
            hasOptions: true
        }
        SettingRow {
            id: fact
            objectName: "fact"
            kind: "info"
            label: "A fact"
            hasOptions: true
        }
    }

    SignalSpy { id: plainActivated; target: plain; signalName: "activated" }
    SignalSpy { id: plainOptions; target: plain; signalName: "optionsRequested" }
    SignalSpy { id: mainActivated; target: withMenu; signalName: "activated" }
    SignalSpy { id: mainOptions; target: withMenu; signalName: "optionsRequested" }
    SignalSpy { id: severalActivated; target: opensMenu; signalName: "activated" }
    SignalSpy { id: severalOptions; target: opensMenu; signalName: "optionsRequested" }
    SignalSpy { id: severalBlocked; target: opensMenu; signalName: "blocked" }

    // Start on the page above the pane: a row that has no menu lets it through.
    Keys.onMenuPressed: host.menuKeys += 1

    TestCase {
        id: tc
        name: "SettingRowOptions"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            host.menuKeys = 0
            for (const spy of [plainActivated, plainOptions, mainActivated, mainOptions, severalActivated, severalOptions, severalBlocked])
                spy.clear()
            pane.forceActiveFocus()
        }

        function focusRow(row) {
            row.forceActiveFocus()
            tryVerify(() => row.activeFocus)
        }

        function ring(row) { return findChild(row, "rowHoldRing") }

        function valueOf(row) { return findChild(row, "value") }

        function hintTexts(row) { return row.hints.map(h => (h.action ?? h.actions.join("_")) + " " + h.text).join("|") }

        // A row without a menu: A acts on the press, as before; Start bubbles to whoever is above.
        function test_a_row_without_a_menu_acts_on_press_and_start_bubbles() {
            focusRow(plain)
            keyPress(Qt.Key_Return)
            compare(plainActivated.count, 1, "on the press, not the release")
            keyRelease(Qt.Key_Return)
            compare(plainActivated.count, 1)
            keyClick(Qt.Key_Menu)
            compare(plainOptions.count, 0)
            compare(host.menuKeys, 1, "Start reached the page above")
            compare(ring(plain), null, "no Hold ring is built for it")
            compare(hintTexts(plain), "accept Select|back Back")
        }

        // RUY-1220: only a row that holds Accept owns an AcceptHold (a Timer and a NumberAnimation); most rows never do.
        function test_only_a_row_that_holds_accept_owns_an_accept_hold() {
            for (const row of [plain, opensMenu, fact]) {
                verify(!row.holdsAccept, row.objectName)
                compare(findChild(row, "rowHold"), null, row.objectName + " owns no AcceptHold")
                compare(row.hold, null)
            }
            for (const row of [withMenu, verbed]) {
                verify(row.holdsAccept, row.objectName)
                verify(findChild(row, "rowHold") !== null, row.objectName + " owns its AcceptHold")
                verify(row.hold !== null)
            }
        }

        // RUY-1709: a dimmed row names no A, but Start still opens the menu of a row that has one, so its hint stays.
        function test_a_dimmed_row_with_a_menu_keeps_only_the_options_hint() {
            const shown = row => ControlState.resolveHints(row, row.hints).map(h => h.action + " " + h.text).join("|")
            withMenu.dimmed = true
            compare(shown(withMenu), "options Options|back Back")
            withMenu.dimmed = false
            compare(shown(withMenu), "accept Select|options Options|back Back")
            plain.dimmed = true
            compare(shown(plain), "back Back")
            plain.dimmed = false
            compare(shown(plain), "accept Select|back Back")
        }

        // RUY-1719: a dimmed row whose A opens the menu ignores A (it says so with `blocked()`) and names no A.
        function test_a_dimmed_row_that_opens_its_menu_on_a_is_blocked() {
            const shown = row => ControlState.resolveHints(row, row.hints).map(h => h.action + " " + h.text).join("|")
            compare(shown(opensMenu), "accept Options|back Back")
            opensMenu.dimmed = true
            compare(shown(opensMenu), "back Back")
            focusRow(opensMenu)
            keyClick(Qt.Key_Return)
            compare(severalBlocked.count, 1, "A says it is blocked")
            compare(severalOptions.count, 0, "and opens no menu")
            compare(severalActivated.count, 0)
            opensMenu.dimmed = false
            keyClick(Qt.Key_Return)
            compare(severalOptions.count, 1, "undimmed: A opens the menu again")
            compare(severalBlocked.count, 1)
            compare(shown(opensMenu), "accept Options|back Back")
        }

        // RUY-1177: an item row can name its own verb on A (a network's "Connect"); the Options hint still follows it.
        function test_an_item_row_can_name_its_verb() {
            compare(hintTexts(verbed), "accept Connect|options Options|back Back")
            compare(hintTexts(withMenu), "accept Select|options Options|back Back", "the default is untouched")
        }

        // ---- the options mark (RUY-2041) ----

        function mark(row) { return findChild(row, "rowOptionsMark") }

        // On the focused row, exactly while the hint bar (the resolver's list) names Options; dimmed rows included.
        function test_the_mark_follows_the_options_hint() {
            for (const dimmed of [false, true]) {
                for (const row of [plain, withMenu, opensMenu, verbed, inUse, fact]) {
                    row.dimmed = dimmed
                    focusRow(row)
                    const named = ControlState.resolveHints(row, row.hints).some(h => h.text === "Options")
                    compare(mark(row)?.visible ?? false, named, row.objectName + (dimmed ? ", dimmed" : ""))
                    row.dimmed = false
                }
            }
            focusRow(plain)
            for (const row of [withMenu, opensMenu, verbed, inUse])
                verify(!mark(row).visible, row.objectName + ": none at rest")
            compare(mark(plain), null, "a row without a menu has no such item")
        }

        function test_the_marks_place_is_kept_free() {
            const placeOf = row => [findChild(row, "label").x, findChild(row, "label").width, valueOf(row).x, valueOf(row).width,
                                    findChild(row, "currentMark").x].join(" ")
            for (const row of [withMenu, inUse]) {
                focusRow(plain)
                const rest = placeOf(row)
                focusRow(row)
                compare(placeOf(row), rest, row.objectName + ": the focus moves nothing")
                row.anchored = true
                verify(!mark(row).visible, "the menu is open")
                row.anchored = false
                const m = mark(row)
                compare(m.width, Theme.iconM)
                compare(row.width - m.mapToItem(row, m.width, 0).x, 26, "26 u from the right edge")
                compare(m.mapToItem(row, 0, m.height / 2).y, row.height / 2, "centred")
                verify(!findChild(m, "optionsMarkDisc").visible, "the glyph alone")
                compare(findChild(m, "optionsMarkGlyph").size, Theme.iconM)
                const end = row === inUse ? findChild(row, "currentMark") : valueOf(row)
                fuzzyCompare(m.mapToItem(row, 0, 0).x - end.x - end.width, Theme.spaceS, 0.01, "what the row shows ends `spaceS` before it")
                verify(findChild(row, "label").x + findChild(row, "label").width <= valueOf(row).x, "and the label before that")
            }
        }

        function test_the_mark_goes_for_the_hold_ring() {
            focusRow(withMenu)
            keyPress(Qt.Key_Return)
            verify(mark(withMenu).visible)
            tryVerify(() => ring(withMenu).shown, 2000)
            verify(!mark(withMenu).visible)
            keyRelease(Qt.Key_Return)
            verify(mark(withMenu).visible, "and comes back with a release")
        }

        // hasOptions: a tap acts on release.
        function test_a_tap_acts_on_release() {
            focusRow(withMenu)
            keyPress(Qt.Key_Return)
            compare(mainActivated.count, 0, "nothing on the press")
            keyRelease(Qt.Key_Return)
            compare(mainActivated.count, 1)
            compare(mainOptions.count, 0)
            tryVerify(() => !ring(withMenu).shown, 2000, "and the ring never stays")
        }

        // hasOptions: holding A shows the Hold ring at the row's right end, then asks for the menu; the release does nothing.
        function test_a_hold_shows_the_ring_and_asks_for_the_menu() {
            focusRow(withMenu)
            keyPress(Qt.Key_Return)
            tryVerify(() => ring(withMenu).shown, 2000, "the ring after holdRingDelayMs")
            // The value gives way to the ring (the layout does not change) and is back when the ring is gone.
            tryVerify(() => valueOf(withMenu).opacity === 0, 2000, "the value fades out under the ring")
            const r = ring(withMenu)
            const end = r.mapToItem(withMenu, r.width, 0).x
            compare(Math.round(end), Math.round(withMenu.width - Theme.spaceXs * withMenu.u), "`spaceXs` inside the right end")
            compare(Math.round(r.mapToItem(withMenu, 0, r.height / 2).y), Math.round(withMenu.height / 2), "vertically centred")
            tryCompare(mainOptions, "count", 1, 3000)
            verify(!ring(withMenu).shown, "the disc goes when the menu is asked for")
            compare(valueOf(withMenu).opacity, 1, "and the value is back at once")
            keyRelease(Qt.Key_Return)
            compare(mainActivated.count, 0, "the release after a hold does nothing")
            compare(mainOptions.count, 1)
        }

        // The press must have been seen on this row: a release that began elsewhere does nothing.
        function test_a_release_whose_press_began_elsewhere_does_nothing() {
            focusRow(withMenu)
            keyRelease(Qt.Key_Return)
            compare(mainActivated.count, 0)
            wait(Theme.longPressMs + 100)
            compare(mainOptions.count, 0, "and starts no hold")
        }

        // Leaving the row while A is held cancels the hold: a hold belongs to one row.
        function test_moving_the_focus_cancels_a_hold() {
            focusRow(withMenu)
            keyPress(Qt.Key_Return)
            tryVerify(() => ring(withMenu).shown, 2000)
            focusRow(plain)
            tryVerify(() => !ring(withMenu).shown, 2000, "the ring is cut")
            compare(valueOf(withMenu).opacity, 1, "and the value returns with it")
            wait(Theme.longPressMs + 100)
            compare(mainOptions.count, 0, "no menu opens for a row that lost the focus")
            keyRelease(Qt.Key_Return)
            compare(mainActivated.count, 0)
        }

        // hasOptions: Start asks for the menu at once, the hint says so.
        function test_start_asks_for_the_menu_and_the_hint_says_so() {
            focusRow(withMenu)
            keyClick(Qt.Key_Menu)
            compare(mainOptions.count, 1)
            compare(host.menuKeys, 0, "Start was taken by the row")
            compare(hintTexts(withMenu), "accept Select|options Options|back Back")
            compare(pane.hints.map(h => h.text).join("|"), "Select|Options|Back", "the pane shows the focused row's hints")
        }

        // acceptOpensOptions: A asks on the press, no ring and no hold; Start asks too; the hint is "A Options" alone.
        function test_a_that_opens_the_menu_on_press() {
            focusRow(opensMenu)
            keyPress(Qt.Key_Return)
            compare(severalOptions.count, 1, "on the press")
            compare(severalActivated.count, 0)
            keyRelease(Qt.Key_Return)
            compare(severalOptions.count, 1)
            compare(ring(opensMenu), null, "no Hold ring where A opens the menu")
            keyClick(Qt.Key_Menu)
            compare(severalOptions.count, 2, "the options button opens the same menu")
            compare(hintTexts(opensMenu), "accept Options|back Back", "no second Start Options hint")
        }

        // A fact has no menu, whatever it is told.
        function test_a_fact_ignores_options() {
            fact.enabled = true
            focusRow(fact)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Menu)
            compare(host.menuKeys, 1, "Start bubbles past a fact")
            compare(hintTexts(fact), "back Back")
        }

        // The anchor look: selectedFill and a DemiBold label while the menu is open, with no focus ring.
        function test_the_anchor_look() {
            focusRow(plain)                         // the menu holds the focus in the Shell; any other row stands in here
            const fill = findChild(withMenu, "rowFill")
            const label = findChild(withMenu, "label")
            verify(fill.color !== Theme.selectedFill)
            compare(label.font.weight, Font.Normal)
            withMenu.anchored = true
            tryCompare(fill, "color", Theme.selectedFill)
            compare(label.font.weight, Theme.weightDemiBold)
            compare(fill.border.width, 0, "no ring")
            withMenu.anchored = false
            tryCompare(label.font, "weight", Font.Normal)
            verify(fill.color !== Theme.selectedFill)
        }
    }
}
