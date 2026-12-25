import QtQuick
import QtTest
import RuyaShell

// RuyaKit's filter bar and its sheets (RUY-1912, 04 §5.8, 02 §1.11) on fake groups, outside any page (no page adopts
// them yet): the bar where the Games page will put it (x 96, y 277, 1728 u wide at 1080p) with the page's modal layer
// over everything; an owner that keeps the state and writes each change back into the groups, as a page will.
Item {
    id: host
    width: 1920
    height: 1080

    // The page: counts the keys that get past the bar or a sheet (Back, LB/RB must reach it from the bar, never from
    // a sheet).
    FocusScope {
        id: page
        anchors.fill: parent
        property var leaked: []
        Keys.onPressed: event => {
            page.leaked = page.leaked.concat([event.key])
            event.accepted = true
        }
        Rectangle {
            anchors.fill: parent
            color: Theme.background
        }

        // The page's modal layer, above the page (in the Shell it is above every page; a key a sheet lets through
        // would reach the Shell's LB/RB section switch).
        Item {
            id: pageOverlay
            anchors.fill: parent
            z: 10
        }
    }

    // Somewhere else to put the focus (the grid, the nav).
    FocusScope {
        id: elsewhere
        width: 10
        height: 10
    }

    // The owner of the state (a page would read and write the profile's filters).
    QtObject {
        id: owner
        property var on: ({})                  // "group:value" -> true
        property string sort: "played"
        property string size: "m"
        property string query: ""
        property var sources: ["rom", "steam", "flatpak", "play"]
        property int systemCount: 6
        property var sizes: ["s", "m"]

        property var sourceNames: ({ rom: "ROM", steam: "Steam", flatpak: "Store (Flatpak)", play: ".play" })
        function systemKey(i) { return i === 0 ? "pc" : "sys" + (i < 10 ? "0" : "") + i }
        function systemName(i) { return i === 0 ? "PC" : "System " + (i < 10 ? "0" : "") + i }

        readonly property var groups: {
            const isOn = (g, v) => on[g + ":" + v] === true
            const systems = []
            for (let i = 0; i < systemCount; ++i)
                systems.push({ key: systemKey(i), label: systemName(i), on: isOn("system", systemKey(i)) })
            return [
                { key: "source", title: "Source", kind: "multi",
                  values: sources.map(k => ({ key: k, label: sourceNames[k], on: isOn("source", k) })) },
                { key: "system", title: "System", kind: "multi", values: systems },
                { key: "sort", title: "Sort", kind: "single",
                  values: [{ key: "played", label: "Recently played", on: sort === "played" },
                           { key: "name", label: "Name", on: sort === "name" },
                           { key: "added", label: "Recently added", on: sort === "added" }] },
                { key: "view", title: "View", kind: "choice", label: "Card size",
                  values: sizes.map(k => ({ key: k, label: ({ s: "Small", m: "Medium" })[k], on: size === k })) }
            ]
        }
        function set(group, value, state) {
            const next = Object.assign({}, on)
            if (state)
                next[group + ":" + value] = true
            else
                delete next[group + ":" + value]
            on = next
        }
        function flip(group, value) { set(group, value, on[group + ":" + value] !== true) }
        function choose(group, value) {
            if (group === "sort")
                sort = value
            else
                size = value
        }
        function clear() {
            on = ({})
            query = ""
        }
        function reset() {
            on = ({})
            sort = "played"
            size = "m"
            query = ""
            sources = ["rom", "steam", "flatpak", "play"]
            systemCount = 6
            sizes = ["s", "m"]
            sourceNames = ({ rom: "ROM", steam: "Steam", flatpak: "Store (Flatpak)", play: ".play" })
        }
    }

    Component {
        id: barComponent
        FilterBar {
            x: 96 * u
            y: 277 * u
            width: 1728 * u
            overlay: pageOverlay
            groups: owner.groups
            query: owner.query
            buttons: [{ title: "Filter", icon: "filter_list", groupKeys: ["source", "system"] },
                      { title: "Sort & view", icon: "sort", groupKeys: ["sort", "view"] }]
            onToggled: (group, value) => owner.flip(group, value)
            onChosen: (group, value) => owner.choose(group, value)
            onCleared: owner.clear()
        }
    }

    SignalSpy { id: toggledSpy; signalName: "toggled" }
    SignalSpy { id: chosenSpy; signalName: "chosen" }
    SignalSpy { id: clearedSpy; signalName: "cleared" }
    SignalSpy { id: searchSpy; signalName: "searchRequested" }
    SignalSpy { id: upSpy; signalName: "exitUp" }
    SignalSpy { id: downSpy; signalName: "exitDown" }

    TestCase {
        id: tc
        name: "FilterBar"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            owner.reset()
            page.leaked = []
        }

        function cleanup() {
            DeviceSettings.reducedMotion = false
            Display.setUiScale(0)
            host.width = 1920
            host.height = 1080
        }

        function makeBar(props) {
            const bar = createTemporaryObject(barComponent, page, props ?? {})
            verify(bar)
            for (const spy of [toggledSpy, chosenSpy, clearedSpy, searchSpy, upSpy, downSpy]) {
                spy.target = bar
                spy.clear()
            }
            bar.forceActiveFocus()
            tryVerify(() => button(bar, 0).activeFocus || button(bar, 1).activeFocus, 1000, "the bar lands on its first button")
            return bar
        }
        function button(bar, i) { return findChild(bar, "filterButton_" + i) }
        function chip(bar, group, value) { return findChild(bar, "filterChip_" + group + "_" + value) }
        function sheetOf(bar) { return findChild(pageOverlay, "filterSheet") }
        function row(bar, group, value) { return findChild(pageOverlay, "filterSheetRow_" + group + (value === undefined ? "" : "_" + value)) }
        function shown(item) { return item !== null && item.visible && item.enabled && item.opacity > 0 }
        // The item's rectangle in the window.
        function rectOf(item) {
            const p = item.mapToItem(host, 0, 0)
            return { x: p.x, y: p.y, w: item.width, h: item.height }
        }
        // The width the chips, "+N more" and Clear all take with `k` chips shown (04 §5.8: spaceS apart).
        function leftWidth(bar, k) {
            const chips = bar.chosenValues
            const sample = chip(bar, chips[0].group, chips[0].value)
            const more = findChild(bar, "filterMore")
            const widths = chips.slice(0, k).map(c => bar.pillWidth(sample, c.label))
            if (k < chips.length)
                widths.push(bar.pillWidth(more, "+" + (chips.length - k) + " more"))
            widths.push(findChild(bar, "filterClear").width)
            return widths.reduce((a, b) => a + b, 0) + (widths.length - 1) * Theme.spaceS
        }
        // The rows of a pane that lie whole inside its view.
        function rowsInView(pane) {
            const view = pane.viewport
            return pane.settingRows().filter(r => isInView(r, view))
        }
        function isInView(item, view) {
            const y = item.mapToItem(view, 0, 0).y
            return y > -0.5 && y + item.height <= view.height + 0.5
        }
        function settle() { wait(Theme.glideMs + Theme.focusMs + 50) }
        function argsOf(spy, i) { return Array.prototype.slice.call(spy.signalArguments[i]) }

        // ---- the bar ------------------------------------------------------------------------------

        function test_bar_geometry_at_1080p() {
            const bar = makeBar()
            compare(bar.height, Theme.buttonHeight)
            const search = findChild(bar, "filterSearch")
            const r = rectOf(search)
            compare(r.x, 96)
            compare(r.y, 277)
            compare(r.h, 76)
            const filter = rectOf(button(bar, 0))
            const sort = rectOf(button(bar, 1))
            fuzzyCompare(sort.x + sort.w, 1824, 0.5)
            fuzzyCompare(filter.x + filter.w + Theme.spaceS, sort.x, 0.5)
            compare(filter.y, 277)
            compare(filter.h, 76)
            // Padding spaceL both sides, the icon at iconM, spaceS before the label.
            const label = findChild(button(bar, 0), "chipLabel")
            fuzzyCompare(label.mapToItem(button(bar, 0), 0, 0).x, Theme.spaceL + Theme.iconM + Theme.spaceS, 0.5)
            verify(!label.truncated)
        }

        function test_chip_and_pill_looks() {
            owner.set("source", "rom", true)
            owner.set("source", "steam", true)
            const bar = makeBar()
            const c = chip(bar, "source", "rom")
            verify(c)
            const face = findChild(c, "chipFace")
            tryCompare(face, "color", Theme.selectedFill, 1000, "a filter chip at rest is the selection look")
            compare(face.border.width, 0, "with no rim")
            verify(findChild(c, "chipClose").visible)
            const label = findChild(c, "chipLabel")
            compare(label.font.weight, Theme.weightDemiBold)
            compare(label.textFormat, Text.PlainText)
            const clear = findChild(bar, "filterClear")
            verify(clear)
            const clearFace = findChild(clear, "chipFace")
            tryCompare(clearFace, "color", Theme.blurMax > 0 ? Theme.glass : Theme.glassOpaque)
            compare(clearFace.border.width, Theme.hairlineAt(1))
            compare(findChild(clear, "chipLabel").font.weight, Font.Normal)
            // Focused: focusFill and the ring on the pill's edge.
            c.forceActiveFocus()
            tryCompare(face, "color", Theme.focusFill)
            compare(face.border.width, Theme.focusRingWidth)
            compare(face.border.color, Theme.focusRing)
            // The Search field: a Regular placeholder with no fill of its own, then the query in the filter-on look.
            const search = findChild(bar, "filterSearch")
            compare(findChild(search, "chipLabel").color, Theme.text)
            compare(findChild(search, "chipLabel").font.weight, Font.Normal)
            compare(findChild(search, "chipLabel").text, "Search")
            owner.query = "zelda"
            compare(findChild(search, "chipLabel").text, "zelda")
            compare(findChild(search, "chipLabel").font.weight, Theme.weightDemiBold)
            tryCompare(findChild(search, "chipFace"), "color", Theme.selectedFill)
            compare(findChild(search, "chipFace").border.width, 0)
        }

        function test_chip_label_elides_past_320_and_search_words_past_240() {
            owner.sources = ["rom", "steam"]
            owner.set("source", "rom", true)
            owner.query = "a very long search for something that does not fit"
            const bar = makeBar()
            const search = findChild(bar, "filterSearch")
            fuzzyCompare(search.width, Theme.spaceL + Theme.iconM + Theme.spaceS + 240 + Theme.spaceL, 0.5)
            verify(findChild(search, "chipLabel").truncated)
            const c = chip(bar, "source", "rom")
            verify(!findChild(c, "chipLabel").truncated, "a short label is whole")
            const before = c.width
            owner.sourceNames = ({ rom: "A ROM source with a name far longer than any chip may draw", steam: "Steam" })
            fuzzyCompare(c.width, Theme.spaceL + 320 + Theme.spaceXs + Theme.iconM + Theme.spaceM, 0.5)
            verify(findChild(c, "chipLabel").truncated)
            verify(c.width > before)
            compare(c.Accessible.name.indexOf("A ROM source with a name far longer than any chip may draw"), 0, "the whole name is the accessible name")
        }

        function test_clear_all_with_two_filters_or_search_words() {
            const bar = makeBar()
            verify(!findChild(bar, "filterClear"))
            owner.set("source", "rom", true)
            verify(!findChild(bar, "filterClear"), "one filter: no Clear all")
            owner.set("source", "rom", false)
            owner.query = "zelda"
            verify(findChild(bar, "filterClear"), "words alone have it")
            compare(bar.filterCount, 1)
            owner.set("source", "rom", true)
            verify(findChild(bar, "filterClear"))
            compare(bar.filterCount, 2)
            compare(button(bar, 0).Accessible.name, "Filter, 2 filters on")
            compare(button(bar, 1).Accessible.name, "Sort & view")
            owner.query = ""
            tryVerify(() => !shown(findChild(bar, "filterClear")))
            owner.set("system", "pc", true)
            tryVerify(() => shown(findChild(bar, "filterClear")))
            tryCompare(findChild(bar, "filterClear"), "opacity", 1)
            // Clear all is the last of the chips, before the buttons.
            const clear = rectOf(findChild(bar, "filterClear"))
            verify(clear.x > rectOf(chip(bar, "system", "pc")).x)
            verify(clear.x + clear.w < rectOf(button(bar, 0)).x)
        }

        function test_chips_follow_the_sheets_order() {
            owner.set("system", "sys02", true)
            owner.set("source", "steam", true)
            owner.set("system", "pc", true)
            const bar = makeBar()
            const xs = [chip(bar, "source", "steam"), chip(bar, "system", "pc"), chip(bar, "system", "sys02")].map(c => rectOf(c).x)
            verify(xs[0] < xs[1] && xs[1] < xs[2], JSON.stringify(xs))
            fuzzyCompare(xs[0], 96 + findChild(bar, "filterSearch").width + Theme.spaceS, 0.5)
        }

        function test_fold_into_more_before_clear_all() {
            owner.systemCount = 20
            owner.set("source", "rom", true)
            for (let i = 1; i < 12; ++i)
                owner.set("system", owner.systemKey(i), true)
            const bar = makeBar()
            const more = findChild(bar, "filterMore")
            verify(shown(more), "the chips do not fit")
            const n = bar.foldedCount
            verify(n > 0)
            compare(findChild(more, "chipLabel").text, "+" + n + " more")
            compare(more.Accessible.name, n + " more filters")
            // Shown chips, +N more, Clear all, then the buttons: in that order, spaceS apart, and within the room.
            const items = bar.stops().slice(1, -2)
            compare(items[items.length - 1], findChild(bar, "filterClear"))
            compare(items[items.length - 2], more)
            for (let k = 1; k < items.length; ++k)
                fuzzyCompare(items[k].x, items[k - 1].x + items[k - 1].width + Theme.spaceS, 0.5)
            const clearR = rectOf(items[items.length - 1])
            verify(clearR.x + clearR.w + Theme.spaceS <= rectOf(button(bar, 0)).x + 0.5, "Clear all ends a spaceS before Filter")
            // One chip more would not have fitted: the fold is as late as it can be.
            const shownChips = items.length - 2
            compare(shownChips + n, 12)
            verify(leftWidth(bar, shownChips) <= bar.room + 0.5)
            verify(leftWidth(bar, shownChips + 1) > bar.room, "one more chip does not fit")
            // Fewer filters: nothing folds any more.
            owner.on = ({ "source:rom": true, "system:pc": true })
            tryVerify(() => !shown(findChild(bar, "filterMore")))
            compare(bar.foldedCount, 0)
        }

        // A place too narrow for the folded bar (a large UI size): the buttons are icons first, then the Search field, then
        // Clear all goes; nothing overlaps at any width, and with the room the words come back.
        function rightOf(bar, item) { return item.mapToItem(bar, item.width, 0).x }
        function standsApart(bar) {
            return bar.stops().every((s, i, all) => i === 0 || s.mapToItem(bar, 0, 0).x >= rightOf(bar, all[i - 1]) + Theme.spaceS - 0.5)
        }
        function test_a_narrow_bar_gives_way_in_steps() {
            for (const v of ["rom", "steam", "flatpak"])
                owner.set("source", v, true)
            owner.query = "a very long search for something"
            const bar = makeBar()
            const word = i => findChild(button(bar, i), "chipLabel").visible
            const seen = []
            for (let w = 1728; w >= 620; w -= 12) {
                bar.width = w
                tryVerify(() => Math.abs(rightOf(bar, button(bar, 1)) - w) < 0.5)
                if (!seen.includes(bar.squeeze))
                    seen.push(bar.squeeze)
                tryVerify(() => standsApart(bar), 1000, "at " + w + " two items overlap")
                compare([word(0), word(1)], [bar.squeeze < 1, bar.squeeze < 1])
                compare(findChild(findChild(bar, "filterSearch"), "chipLabel").visible, bar.squeeze < 2)
                compare(shown(findChild(bar, "filterClear")), bar.squeeze < 3)
            }
            compare(seen, [0, 1, 2, 3])
            compare(button(bar, 0).Accessible.name, "Filter, 4 filters on", "a screen reader still says it")
            compare(findChild(findChild(bar, "filterMore"), "chipLabel").text, "+3")
            bar.width = 1728
            compare(bar.squeeze, 0)
            tryVerify(() => shown(findChild(bar, "filterClear")) && word(0))
        }

        function test_focus_order_left_right_stop_at_the_ends() {
            owner.set("source", "rom", true)
            owner.set("source", "steam", true)
            const bar = makeBar()
            const search = findChild(bar, "filterSearch")
            const rom = chip(bar, "source", "rom")
            const steam = chip(bar, "source", "steam")
            const clear = findChild(bar, "filterClear")
            verify(button(bar, 0).activeFocus, "the bar opens on Filter")
            keyClick(Qt.Key_Right)
            verify(button(bar, 1).activeFocus)
            keyClick(Qt.Key_Right)
            verify(button(bar, 1).activeFocus, "Sort & view is the end: no wrap")
            keyClick(Qt.Key_Left)
            verify(button(bar, 0).activeFocus)
            keyClick(Qt.Key_Left)
            verify(clear.activeFocus)
            compare(bar.hints[0].text, "Clear all")
            keyClick(Qt.Key_Left)
            verify(steam.activeFocus)
            compare(bar.hints[0].text, "Remove")
            keyClick(Qt.Key_Left)
            verify(rom.activeFocus)
            keyClick(Qt.Key_Left)
            verify(search.activeFocus)
            compare(bar.hints.map(h => h.text), ["Open", "Back", "Sections"])
            compare(bar.hints[2].actions, ["tabPrev", "tabNext"])
            keyClick(Qt.Key_Left)
            verify(search.activeFocus, "Search is the start: no wrap")
            compare(page.leaked, [], "Left and Right never leave the bar")
            // Up and Down hand off to the page; Back and LB/RB bubble to it.
            keyClick(Qt.Key_Up)
            compare(upSpy.count, 1)
            keyClick(Qt.Key_Down)
            compare(downSpy.count, 1)
            verify(search.activeFocus)
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_PageDown)
            keyClick(Qt.Key_PageUp)
            compare(page.leaked, [Qt.Key_Escape, Qt.Key_PageDown, Qt.Key_PageUp])
        }

        function test_reentering_lands_on_the_item_it_last_had() {
            owner.set("source", "rom", true)
            const bar = makeBar()
            keyClick(Qt.Key_Left)
            const rom = chip(bar, "source", "rom")
            verify(rom.activeFocus)
            elsewhere.forceActiveFocus()
            verify(!bar.activeFocus)
            bar.forceActiveFocus()
            verify(rom.activeFocus, "the item it left")
        }

        function test_search_asks_the_owner() {
            const bar = makeBar()
            findChild(bar, "filterSearch").forceActiveFocus()
            keyClick(Qt.Key_Return)
            compare(searchSpy.count, 1)
            compare(findChild(bar, "filterSearch").Accessible.name, "Search")
            owner.query = "mario"
            verify(findChild(bar, "filterSearch").Accessible.name.indexOf("Search: mario. Press ") === 0)
        }

        // A held key stops at the bar; a new press leaves it.
        function test_a_held_up_or_down_does_not_leave_the_bar() {
            const bar = makeBar()
            for (const [key, spy] of [[Qt.Key_Up, upSpy], [Qt.Key_Down, downSpy]]) {
                keySender.hold(host.Window.window, key, 5)
                compare(spy.count, 1, "the press, not its repeats")
            }
            compare(page.leaked, [])
        }

        function test_accept_on_a_chip_removes_it_and_focus_goes_next_else_previous_else_filter() {
            owner.set("source", "rom", true)
            owner.set("source", "steam", true)
            owner.set("system", "pc", true)
            const bar = makeBar()
            const rom = chip(bar, "source", "rom")
            rom.forceActiveFocus()
            keyClick(Qt.Key_Return)
            compare(toggledSpy.count, 1)
            compare(argsOf(toggledSpy, 0), ["source", "rom"])
            compare(owner.on["source:rom"], undefined, "the owner turned it off")
            tryVerify(() => chip(bar, "source", "steam").activeFocus, 1000, "the next chip")
            // The last chip: the previous one.
            chip(bar, "system", "pc").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => chip(bar, "source", "steam") && chip(bar, "source", "steam").activeFocus, 1000, "the previous chip")
            // The only chip: Filter.
            keyClick(Qt.Key_Return)
            tryVerify(() => button(bar, 0).activeFocus, 1000, "Filter")
            tryVerify(() => !chip(bar, "source", "steam"), 1000, "the removed chip is gone once it faded")
            compare(toggledSpy.count, 3)
        }

        function test_the_removed_chip_fades_and_the_others_glide() {
            Theme.motionFactor = 1.0          // the subject is the motion: the durations as designed
            owner.set("source", "rom", true)
            owner.set("source", "steam", true)
            owner.set("system", "pc", true)
            const bar = makeBar()
            const steam = chip(bar, "source", "steam")
            const from = steam.x
            const rom = chip(bar, "source", "rom")
            rom.forceActiveFocus()
            keyClick(Qt.Key_Return)
            verify(chip(bar, "source", "rom") === rom && !rom.enabled, "the removed chip stays while it fades")
            tryVerify(() => rom.opacity > 0 && rom.opacity < 1, Theme.focusMs)
            tryVerify(() => steam.x < from && steam.x > from - rom.width - Theme.spaceS, Theme.glideMs, "the next chip glides")
            tryCompare(steam, "x", rom.x, Theme.glideMs + 200)
            tryVerify(() => !chip(bar, "source", "rom"), Theme.focusMs + 200)
        }

        function test_reduced_motion_removes_a_chip_at_once() {
            DeviceSettings.reducedMotion = true
            owner.set("source", "rom", true)
            owner.set("source", "steam", true)
            const bar = makeBar()
            const steam = chip(bar, "source", "steam")
            chip(bar, "source", "rom").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryCompare(steam, "x", findChild(bar, "filterSearch").width + Theme.spaceS, 50, "a cut, no glide")
            tryVerify(() => !chip(bar, "source", "rom"), 100)
        }

        function test_clear_all_clears_and_focus_goes_to_filter() {
            owner.set("source", "rom", true)
            owner.query = "mario"
            const bar = makeBar()
            findChild(bar, "filterClear").forceActiveFocus()
            keyClick(Qt.Key_Return)
            compare(clearedSpy.count, 1)
            verify(button(bar, 0).activeFocus)
            compare(owner.query, "")
            tryVerify(() => !findChild(bar, "filterClear") && !chip(bar, "source", "rom"))
            verify(button(bar, 0).activeFocus)
        }

        // A library with one source and no system values: no filter group, so no Filter button; a filter that was
        // kept (its group shrank) is still a chip, and its removal lands on Sort & view.
        function test_without_a_filter_group_sort_and_view_stands_alone_and_is_the_fallback() {
            owner.sources = ["rom"]
            owner.systemCount = 1
            owner.set("source", "rom", true)
            owner.query = "x"
            const bar = makeBar()
            verify(!button(bar, 0).visible, "no Filter")
            verify(button(bar, 1).visible)
            verify(button(bar, 1).activeFocus, "the bar opens on Sort & view")
            fuzzyCompare(rectOf(button(bar, 1)).x + button(bar, 1).width, 1824, 0.5)
            chip(bar, "source", "rom").forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => button(bar, 1).activeFocus, 1000, "Sort & view when Filter is hidden")
        }

        function test_focus_falls_back_when_its_item_disappears() {
            owner.set("source", "rom", true)
            owner.set("source", "steam", true)
            const bar = makeBar()
            findChild(bar, "filterClear").forceActiveFocus()
            owner.set("source", "steam", false)           // from elsewhere: Clear all goes
            tryVerify(() => button(bar, 0).activeFocus, 1000, "Clear all gone: Filter")
            button(bar, 0).forceActiveFocus()
            owner.sources = ["rom"]                       // Filter goes (no group with two values)
            owner.systemCount = 1
            tryVerify(() => button(bar, 1).activeFocus, 1000, "Filter gone: Sort & view")
        }

        function test_a_held_accept_removes_one_chip() {
            owner.set("source", "rom", true)
            owner.set("source", "steam", true)
            owner.set("source", "flatpak", true)
            const bar = makeBar()
            chip(bar, "source", "rom").forceActiveFocus()
            // As a real hold: the press removes ROM, the focus lands on Steam, then the repeats arrive.
            keySender.press(host.Window.window, Qt.Key_Return)
            tryVerify(() => chip(bar, "source", "steam").activeFocus)
            for (let i = 0; i < 4; ++i)
                keySender.press(host.Window.window, Qt.Key_Return, true)
            keySender.release(host.Window.window, Qt.Key_Return)
            settle()
            compare(toggledSpy.count, 1, "the repeats remove nothing")
            verify(chip(bar, "source", "steam").activeFocus)
        }

        // ---- the sheets ---------------------------------------------------------------------------

        function test_filter_opens_its_sheet_on_the_first_row_with_no_scrim() {
            const bar = makeBar()
            keyClick(Qt.Key_Return)
            const sheet = sheetOf(bar)
            verify(sheet.shown)
            compare(sheet.title, "Filter")
            verify(row(bar, "source", "rom").activeFocus)
            verify(!bar.activeFocus, "the sheet holds the focus")
            tryCompare(sheet, "opacity", 1)
            verify(!row(bar, "sort", "played"), "the Filter sheet holds Source and System only")
            // No scrim: nothing of the sheet lies over the page left of the panel.
            compare(sheet.childAt(100, 500), null)
            compare(sheet.childAt(1100, 300), null)
            verify(sheet.childAt(1500, 300) !== null)
            // Accessible: a dialog named by its title, group names are headings.
            compare(sheet.Accessible.role, Accessible.Dialog)
            compare(sheet.Accessible.name, "Filter")
            compare(findChild(pageOverlay, "filterSheetLabel_source").Accessible.role, Accessible.Heading)
            compare(row(bar, "source", "rom").Accessible.name, "ROM, off")
        }

        function test_sheet_geometry_data() {
            return [
                { tag: "1080p filter, long System list", w: 1920, h: 1080, button: 0, systems: 60 },
                { tag: "720p filter, long System list", w: 1280, h: 720, button: 0, systems: 60 },
                { tag: "1080p sort and view", w: 1920, h: 1080, button: 1, systems: 6 },
                { tag: "720p sort and view", w: 1280, h: 720, button: 1, systems: 6 },
                { tag: "1080p filter, two sources only", w: 1920, h: 1080, button: 0, systems: 1 }
            ]
        }
        function test_no_short_label_elides_data() {
            return [ { tag: "1080p", w: 1920, h: 1080 }, { tag: "720p", w: 1280, h: 720 } ]
        }
        // At 720p the paddings are fractional: a label must still get its whole width (the Search placeholder once
        // read "Sear...").
        function test_no_short_label_elides(data) {
            host.width = data.w
            host.height = data.h
            owner.set("source", "rom", true)
            owner.set("system", "pc", true)
            const bar = makeBar({ u: data.h / 1080 })
            const labels = [findChild(bar, "filterSearch"), chip(bar, "source", "rom"), chip(bar, "system", "pc"),
                            findChild(bar, "filterClear"), button(bar, 0), button(bar, 1)].map(p => findChild(p, "chipLabel"))
            for (const l of labels)
                verify(!l.truncated, l.text + " is whole at " + data.tag)
        }

        function test_sheet_geometry(data) {
            host.width = data.w
            host.height = data.h
            const u = data.h / 1080
            owner.systemCount = data.systems
            if (data.systems === 1)
                owner.sources = ["rom", "steam"]
            const bar = makeBar({ u: u })
            button(bar, data.button).forceActiveFocus()
            keyClick(Qt.Key_Return)
            const sheet = sheetOf(bar)
            tryCompare(sheet, "slide", 0)
            const panel = findChild(sheet, "filterSheetPanel")
            const r = rectOf(panel)
            fuzzyCompare(r.x, 1184 * u, 0.5)
            fuzzyCompare(r.x + r.w, 1824 * u, 0.5)
            fuzzyCompare(r.y, 170 * u, 0.5)
            const pane = findChild(sheet, "filterSheetPane")
            fuzzyCompare(rectOf(pane).x, 1220 * u, 0.5)
            fuzzyCompare(pane.width, 568 * u, 0.5)
            fuzzyCompare(rectOf(pane).y, 271 * u, 1)
            fuzzyCompare(rectOf(findChild(sheet, "filterSheetTitle")).y, 194 * u, 0.5)
            const expected = Math.min(728 * u, 101 * u + pane.naturalHeight + 36 * u)
            fuzzyCompare(r.h, expected, 0.5)
            verify(r.y + r.h <= 898 * u + 0.5, "never into the hint shade")
            // The design's sums at 1080p (04 §5.8; the labels keep their font's own line height, 41 u there).
            if (data.systems === 60)
                fuzzyCompare(r.h, 728 * u, 0.5)
            else if (data.h === 1080 && data.button === 1)
                fuzzyCompare(r.h, 651, 2)              // 101 + 514 + 36
            else if (data.h === 1080)
                fuzzyCompare(r.h, 370, 2)              // the Apps Filter sheet: one group of two rows
            host.width = 1920
            host.height = 1080
        }

        // A large UI size leaves less than the sheet's height between y 170 and the shade: it starts higher, at most at the
        // safe edge (5 %: 54 px), and never reaches into the shade.
        function test_a_large_ui_size_moves_the_sheet_up_data() {
            return [ { tag: "150 %, long list", scale: 1.5, systems: 60, button: 0, top: 54, bottom: 834 },
                     { tag: "125 %, two sources", scale: 1.25, systems: 1, button: 0, top: 212.5, bottom: 675 },
                     { tag: "200 %, sort and view", scale: 2, systems: 6, button: 1, top: 54, bottom: 770 } ]
        }
        function test_a_large_ui_size_moves_the_sheet_up(data) {
            owner.systemCount = data.systems
            if (data.systems === 1)
                owner.sources = ["rom", "steam"]
            const bar = makeBar({ u: data.scale })
            button(bar, data.button).forceActiveFocus()
            keyClick(Qt.Key_Return)
            const sheet = sheetOf(bar)
            tryCompare(sheet, "slide", 0)
            const r = rectOf(findChild(sheet, "filterSheetPanel"))
            fuzzyCompare(r.y, data.top, 1)
            fuzzyCompare(r.y + r.h, data.bottom, 3)
            verify(rowsInView(findChild(sheet, "filterSheetPane")).some(row => row.activeFocus), "the focused row is whole")
        }

        // A single-choice group starts on the value that is on, in a sheet that scrolls too; any other on its first row.
        function test_a_sheet_opens_on_the_value_that_is_on_data() {
            return [{ tag: "100 %", u: 1 }, { tag: "200 %", u: 2 }]
        }
        function test_a_sheet_opens_on_the_value_that_is_on(data) {
            owner.sort = "added"
            owner.set("source", "steam", true)
            const bar = makeBar({ u: data.u })
            button(bar, 1).forceActiveFocus()
            keyClick(Qt.Key_Return)
            const chosen = row(bar, "sort", "added")
            verify(chosen.activeFocus)
            tryVerify(() => isInView(chosen, sheetOf(bar).pane.viewport), 1000, "and it is whole")
            keyClick(Qt.Key_Escape)
            button(bar, 0).forceActiveFocus()
            keyClick(Qt.Key_Return)
            verify(row(bar, "source", "rom").activeFocus, "Filter opens at the top")
        }

        // At a large UI size the next row shows, cut, in what is left under the last whole one: the scroll cue where the only
        // whole row may have the focus. At 100 % rows are whole (test_long_list_scrolls_by_whole_rows_with_six_rows_and_peeks).
        function test_the_next_row_peeks_at_a_large_ui_size_data() {
            return [125, 150, 200].map(s => ({ tag: s + " %", scale: s }))
        }
        function test_the_next_row_peeks_at_a_large_ui_size(data) {
            owner.systemCount = 60
            Display.setUiScale(data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
            const bar = makeBar({ u: data.scale / 100 })
            keyClick(Qt.Key_Return)
            const pane = sheetOf(bar).pane
            const seen = []
            for (let i = 0; i < 12; ++i) {
                tryVerify(() => rowsInView(pane).some(r => r.activeFocus), 1000, "the focused row is whole")
                const view = pane.viewport
                const whole = rowsInView(pane)
                const next = pane.settingRows()[pane.settingRows().indexOf(whole[whole.length - 1]) + 1]
                const left = pane.height - next.mapToItem(view, 0, 0).y
                const cut = left >= Theme.spaceS * pane.u
                compare(view.height, cut ? pane.height : whole[whole.length - 1].mapToItem(view, 0, 0).y + whole[0].height)
                if (cut)
                    compare(pane.peekBelow, next)
                seen.push(cut)
                keyClick(Qt.Key_Down)
            }
            verify(seen.includes(true), "somewhere on the way there is room for it")
            verify(sheetOf(bar).modalHints.some(h => h.text === "Groups"))
        }

        // Room for a label and one row only: a sheet opened after the other one was scrolled still starts with its label.
        function test_a_low_sheet_opens_with_its_label() {
            const bar = makeBar({ u: 2 })
            keyClick(Qt.Key_Return)
            for (let i = 0; i < 6; ++i)
                keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Escape)
            button(bar, 1).forceActiveFocus()
            keyClick(Qt.Key_Return)
            verify(row(bar, "sort", "played").activeFocus)
            const view = findChild(sheetOf(bar), "filterSheetPane").viewport
            const label = findChild(pageOverlay, "filterSheetLabel_sort")
            verify(label)
            // The view starts at the label's text: its headroom is scrolled past.
            tryVerify(() => Math.abs(label.mapToItem(view, 0, label.headroom).y) < 1, 1000, "the label is on top")
            verify(isInView(row(bar, "sort", "played"), view), "and its first row is whole")
        }

        function test_long_list_scrolls_by_whole_rows_with_six_rows_and_peeks() {
            owner.systemCount = 60
            const bar = makeBar()
            keyClick(Qt.Key_Return)
            const sheet = sheetOf(bar)
            const pane = findChild(sheet, "filterSheetPane")
            // At the top: the Source label and its four rows; the System label is not drawn without its first row.
            const view = pane.viewport
            fuzzyCompare(view.height, 49 + 4 * 84 + 3 * 16, 2)
            const sysLabel = findChild(pageOverlay, "filterSheetLabel_system")
            const labelTop = sysLabel.mapToItem(view, 0, sysLabel.headroom).y
            verify(labelTop >= view.height, "the System label lies past the clip")
            compare(pane.peekBelow, row(bar, "source", "play"), "the last visible row peeks")
            tryCompare(row(bar, "source", "play"), "opacity", Theme.peekOpacity)
            // Down into the System list, to its 20th row.
            for (let i = 0; i < 4 + 20; ++i)
                keyClick(Qt.Key_Down)
            const focusedRow = row(bar, "system", owner.systemKey(20))
            verify(focusedRow.activeFocus)
            tryCompare(focusedRow, "opacity", 1)
            // Six whole rows, never a cut one, at a pitch of 100.
            const inView = rowsInView(pane)
            compare(inView.length, 6)
            fuzzyCompare(view.height, 6 * 84 + 5 * 16, 1)
            for (let k = 1; k < inView.length; ++k)
                fuzzyCompare(inView[k].y - inView[k - 1].y, 100, 0.5)
            fuzzyCompare(inView[0].mapToItem(view, 0, 0).y, 0, 0.5)
            compare(pane.peekAbove, inView[0])
            compare(pane.peekBelow, inView[5])
            tryCompare(inView[0], "opacity", Theme.peekOpacity)
            tryCompare(inView[5], "opacity", Theme.peekOpacity)
            verify(inView.indexOf(focusedRow) > 0 && inView.indexOf(focusedRow) < 5, "one row of look-ahead each way")
            // Back up to the System list's first row: its label comes into view with it, flush with the column's top.
            for (let i = 0; i < 20; ++i)
                keyClick(Qt.Key_Up)
            verify(row(bar, "system", "pc").activeFocus)
            const top = sysLabel.mapToItem(view, 0, sysLabel.headroom).y
            verify(top > -0.5 && top < view.height, "the label is in view with its first row")
        }

        function test_lb_rb_jump_groups_and_never_reach_the_page() {
            owner.systemCount = 60
            const bar = makeBar()
            keyClick(Qt.Key_Return)
            const sheet = sheetOf(bar)
            verify(sheet.pane.groupJumps)
            keyClick(Qt.Key_Down)
            verify(row(bar, "source", "steam").activeFocus)
            keyClick(Qt.Key_PageDown)
            verify(row(bar, "system", "pc").activeFocus, "RB: the next group's first row")
            keyClick(Qt.Key_PageDown)
            verify(row(bar, "system", "pc").activeFocus, "the last group: stays")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_PageUp)
            verify(row(bar, "source", "rom").activeFocus, "LB: the previous group's first row")
            keyClick(Qt.Key_PageUp)
            verify(row(bar, "source", "rom").activeFocus)
            compare(page.leaked, [], "LB/RB stay in the sheet")
        }

        function test_lb_rb_do_nothing_where_the_sheet_does_not_scroll() {
            const bar = makeBar()
            button(bar, 1).forceActiveFocus()
            keyClick(Qt.Key_Return)
            const sheet = sheetOf(bar)
            verify(!sheet.pane.groupJumps)
            verify(row(bar, "sort", "played").activeFocus)
            keyClick(Qt.Key_PageDown)
            verify(row(bar, "sort", "played").activeFocus)
            compare(page.leaked, [])
        }

        function test_sheet_hints_data() {
            return [
                { tag: "a filter row of a scrolling sheet", systems: 60, button: 0, down: 0,
                  hints: [["accept", "Select"], ["back", "Close"], ["tabPrev,tabNext", "Groups"]] },
                { tag: "the Apps Filter sheet", systems: 1, button: 0, down: 0, sources: ["flatpak", "play"],
                  hints: [["accept", "Select"], ["back", "Close"]] },
                { tag: "a Sort row", systems: 6, button: 1, down: 1, hints: [["accept", "Select"], ["back", "Close"]] },
                { tag: "the Card size row", systems: 6, button: 1, down: 3,
                  hints: [["left,right", "Change"], ["accept", "Next"], ["back", "Close"]] }
            ]
        }
        function test_sheet_hints(data) {
            owner.systemCount = data.systems
            if (data.sources)
                owner.sources = data.sources
            const bar = makeBar()
            button(bar, data.button).forceActiveFocus()
            keyClick(Qt.Key_Return)
            for (let i = 0; i < data.down; ++i)
                keyClick(Qt.Key_Down)
            const hints = sheetOf(bar).modalHints
            compare(hints.map(h => [(h.actions ?? [h.action]).join(","), h.text]), data.hints)
            verify(hints.length <= 4)
        }

        function test_each_change_emits_at_once_and_the_chips_follow() {
            owner.systemCount = 60
            const bar = makeBar()
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Return)                   // ROM on
            compare(toggledSpy.count, 1)
            compare(argsOf(toggledSpy, 0), ["source", "rom"])
            verify(row(bar, "source", "rom").checked)
            compare(row(bar, "source", "rom").Accessible.name, "ROM, on")
            verify(chip(bar, "source", "rom"), "the chip is there at once, behind the sheet")
            keyClick(Qt.Key_Return)                   // and off again
            compare(toggledSpy.count, 2)
            verify(!row(bar, "source", "rom").checked)
            verify(!chip(bar, "source", "rom"), "a cut while the sheet is open")
            verify(row(bar, "source", "rom").activeFocus, "the row keeps the focus")
            // Sort & view: a Sort row, then the Card size row.
            keyClick(Qt.Key_Escape)
            verify(button(bar, 0).activeFocus)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)                   // Name
            compare(chosenSpy.count, 1)
            compare(argsOf(chosenSpy, 0), ["sort", "name"])
            verify(row(bar, "sort", "name").current)
            verify(!row(bar, "sort", "played").current)
            compare(row(bar, "sort", "name").Accessible.name, "Name, selected")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            const size = row(bar, "view")
            verify(size.activeFocus)
            compare(size.Accessible.name, "Card size, Medium")
            keyClick(Qt.Key_Right)
            compare(argsOf(chosenSpy, 1), ["view", "s"], "after Medium: Small")
            compare(owner.size, "s")
            keyClick(Qt.Key_Return)
            compare(argsOf(chosenSpy, 2), ["view", "m"])
            keyClick(Qt.Key_Left)
            compare(argsOf(chosenSpy, 3), ["view", "s"])
            verify(size.activeFocus, "Left acts on the Card size row only")
            compare(chosenSpy.count, 4)
            compare(page.leaked, [])
        }

        function test_left_and_right_do_nothing_on_a_toggle_row() {
            const bar = makeBar()
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Right)
            verify(sheetOf(bar).shown, "Left does not close the sheet")
            verify(row(bar, "source", "rom").activeFocus)
            compare(toggledSpy.count, 0)
            keyClick(Qt.Key_Menu)
            verify(sheetOf(bar).shown, "Start does nothing")
            compare(page.leaked, [])
        }

        function test_back_closes_one_level_and_returns_to_the_opener() {
            const bar = makeBar()
            button(bar, 1).forceActiveFocus()
            keyClick(Qt.Key_Return)
            verify(sheetOf(bar).shown)
            keyClick(Qt.Key_Escape)
            verify(!sheetOf(bar).shown)
            verify(button(bar, 1).activeFocus, "Sort & view, the button that opened it")
            compare(page.leaked, [], "Back never leaves the page from the sheet")
            // A held Back closes the sheet only.
            keyClick(Qt.Key_Return)
            verify(sheetOf(bar).shown)
            keySender.hold(host.Window.window, Qt.Key_Escape, 4)
            verify(!sheetOf(bar).shown)
            verify(button(bar, 1).activeFocus)
            compare(page.leaked, [], "the repeats do not leave the page")
        }

        function test_a_held_accept_opens_the_sheet_and_toggles_nothing() {
            const bar = makeBar()
            keySender.hold(host.Window.window, Qt.Key_Return, 4)
            verify(sheetOf(bar).shown)
            verify(row(bar, "source", "rom").activeFocus)
            compare(toggledSpy.count, 0, "the repeats reach the first row and do nothing")
            keySender.hold(host.Window.window, Qt.Key_Return, 4)
            compare(toggledSpy.count, 1, "a held Accept on a row toggles once")
        }

        function test_more_opens_on_the_first_folded_value_and_returns_there() {
            owner.systemCount = 30
            for (let i = 1; i < 16; ++i)
                owner.set("system", owner.systemKey(i), true)
            const bar = makeBar()
            const more = findChild(bar, "filterMore")
            verify(shown(more))
            more.forceActiveFocus()
            compare(bar.hints[0].text, "Open")
            keyClick(Qt.Key_Return)
            const sheet = sheetOf(bar)
            verify(sheet.shown)
            compare(sheet.title, "Filter")
            const first = 16 - bar.foldedCount
            verify(first > 1)
            verify(row(bar, "system", owner.systemKey(first)).activeFocus, "on the first value without a chip")
            keyClick(Qt.Key_Escape)
            verify(more.activeFocus, "+N more is still there: back on it")
            // Turn values off in the sheet until nothing folds: +N more goes, the focus returns to Filter.
            keyClick(Qt.Key_Return)
            for (let i = 0; i < first; ++i)
                keyClick(Qt.Key_Up)
            verify(row(bar, "system", "pc").activeFocus)
            for (let i = 1; i < 16; ++i) {
                keyClick(Qt.Key_Down)
                keyClick(Qt.Key_Return)
            }
            verify(!shown(findChild(bar, "filterMore")))
            keyClick(Qt.Key_Escape)
            verify(button(bar, 0).activeFocus, "the opener went: Filter")
        }

        function test_reduced_motion_opens_and_closes_the_sheet_as_cuts() {
            DeviceSettings.reducedMotion = true
            const bar = makeBar()
            keyClick(Qt.Key_Return)
            const sheet = sheetOf(bar)
            tryCompare(sheet, "opacity", 1, 50)
            compare(sheet.slide, 0)
            compare(Theme.overlayMs, 0)
            keyClick(Qt.Key_Escape)
            tryCompare(sheet, "opacity", 0, 50)
            verify(!sheet.visible)
        }

        function test_the_sheet_slides_in_from_the_right() {
            Theme.motionFactor = 1.0          // the subject is the motion: the durations as designed
            const bar = makeBar()
            keyClick(Qt.Key_Return)
            const sheet = sheetOf(bar)
            verify(sheet.slide > 0, "it starts pageSlide to the right")
            tryVerify(() => sheet.opacity > 0 && sheet.opacity < 1, Theme.overlayMs)
            tryCompare(sheet, "slide", 0, Theme.overlayMs + 200)
            tryCompare(sheet, "opacity", 1, 200)
            keyClick(Qt.Key_Escape)
            verify(button(bar, 0).activeFocus, "the focus is back at once")
            compare(sheet.slide, 0, "it fades without moving")
            tryCompare(sheet, "opacity", 0, Theme.focusMs + 200)
        }
    }
}
