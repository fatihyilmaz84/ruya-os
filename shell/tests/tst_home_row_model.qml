import QtQuick
import QtTest
import RuyaShell

// Which rows Home has and what is in them (02 §1.10, RUY-1881): HomeRowModel alone, on made-up lists. In the Shell, with a
// profile's stored Home: tst_home_rows.
Item {
    width: 320
    height: 240

    Component { id: modelComponent; HomeRowModel {} }
    SignalSpy { id: rowsSpy; signalName: "rowsChanged" }

    TestCase {
        id: tc
        name: "HomeRowModel"

        readonly property real day: 86400
        readonly property real now: 1800000000
        readonly property var standard: [{ id: "continue", hidden: false }, { id: "pinned", hidden: false }, { id: "added", hidden: false }]

        function cleanup() { DeviceSettings.language = "en" }

        // An item played `played` (0: never) and in the library for `age` days (undefined: not known).
        function item(id, played, age) {
            return { id: id, title: id, lastPlayed: played, added: age === undefined ? 0 : now - age * day, installations: [{ id: id }] }
        }
        function played(count) {
            return Array.from({ length: count }, (_, n) => item("p" + n, 1000 - n))
        }
        function make(props) {
            const model = createTemporaryObject(modelComponent, tc, Object.assign({ layout: standard, nowMs: now * 1000 }, props))
            verify(model)
            return model
        }
        // "row:id id;row:": the rows as the column gets them.
        function seen(model) {
            return model.rows.map(r => r.id + ":" + r.ids.join(" ")).join(";")
        }
        function ids(model, row) { return model.rows.find(r => r.id === row).ids }

        function test_rows_come_in_the_players_order_without_the_hidden_ones() {
            const items = [item("a", 9), item("b", 0, 1)]
            const model = make({ items: items, pinnedIds: ["b"] })
            compare(seen(model), "continue:a;pinned:b;added:b")
            model.layout = [{ id: "added", hidden: false }, { id: "continue", hidden: true }, { id: "pinned", hidden: false }]
            compare(seen(model), "added:b;pinned:b")
            compare(model.rows.map(r => r.title), ["Recently added", "Pinned"])
        }

        // The stored Home may name an item by any of its installations (they were linked after it was read).
        function test_pinned_and_hidden_are_asked_by_item() {
            const linked = { id: "a", title: "A", lastPlayed: 9, added: 0, installations: [{ id: "a" }, { id: "a2" }] }
            const model = make({ items: [linked, item("b", 5)], pinnedIds: ["a2"], hiddenIds: ["b", "gone"] })
            compare([model.isPinned("a"), model.isPinned("b"), model.isPinned("gone")], [true, false, false])
            compare([model.isHidden("a"), model.isHidden("b")], [false, true])
            model.hiddenIds = ["a2"]
            compare([model.isHidden("a"), model.isHidden("b")], [true, false])
        }

        // What Settings > Home lists: each row with its name, hidden or not, and the hidden items by title.
        function test_every_row_and_the_hidden_items_have_their_names() {
            const linked = { id: "a", title: "Zed", lastPlayed: 9, added: 0, installations: [{ id: "a" }, { id: "a2" }] }
            const model = make({ items: [linked, item("b", 5), item("c", 0)], hiddenIds: ["a", "a2", "c", "gone"],
                                 layout: [{ id: "added", hidden: true }, { id: "someday", hidden: false }, { id: "app:org.x.Y", hidden: false }, { id: "continue", hidden: false }] })
            compare(model.allRows, [{ id: "added", title: "Recently added", hidden: true }, { id: "app:org.x.Y", title: "org.x.Y", hidden: false },
                                    { id: "continue", title: "Continue playing", hidden: false }])
            compare(model.hiddenItems.map(i => i.id), ["c", "a"], "each once")
            compare(model.titleOf("someday"), "")
        }

        function test_hidden_items_stand_in_the_ui_languages_order() {
            const model = make({ items: ["Dama", "Çay", "Cep"].map(t => ({ id: t, title: t, installations: [{ id: t }] })),
                                 hiddenIds: ["Dama", "Çay", "Cep"] })
            compare(model.hiddenItems.map(i => i.id), ["Çay", "Cep", "Dama"])
            DeviceSettings.language = "tr"
            compare(model.hiddenItems.map(i => i.id), ["Cep", "Çay", "Dama"])
        }

        function test_no_row_before_the_home_is_read() {
            compare(make({ items: played(3), layout: [] }).rows, [])
        }

        function test_a_row_it_cannot_draw_is_passed_over() {
            const layout = [{ id: "app:org.example.App", hidden: false }, { id: "someday", hidden: false }].concat(standard)
            compare(seen(make({ items: played(1), layout: layout })), "continue:p0;pinned:;added:")
        }

        function test_continue_playing_running_first_then_last_played_eight_at_most() {
            const items = played(10).concat([item("new", 0, 1), item("never", 0)])
            const model = make({ items: items })
            compare(ids(model, "continue"), ["p0", "p1", "p2", "p3", "p4", "p5", "p6", "p7"])
            model.runningIds = ["p9", "never"]
            compare(ids(model, "continue"), ["p9", "never", "p0", "p1", "p2", "p3", "p4", "p5"])
        }

        // A hidden item makes room for the ninth: the eight are taken after the hiding.
        function test_a_hidden_item_is_in_no_row_and_the_next_moves_up() {
            const items = played(9).concat([item("new", 0, 1), item("newer", 0, 0.5)])
            const model = make({ items: items, pinnedIds: ["p1", "new", "p2"], hiddenIds: ["p1", "new"], runningIds: ["p1"] })
            compare(seen(model), "continue:p0 p2 p3 p4 p5 p6 p7 p8;pinned:p2;added:newer")
        }

        function test_nothing_played_yet_shows_what_is_installed() {
            const items = Array.from({ length: 10 }, (_, n) => item("i" + n, 0))
            const model = make({ items: items })
            compare(model.rows[0].title, "Installed")
            compare(ids(model, "continue").length, 8)
            // The one played game is hidden: the row is empty, and it does not turn into "Installed".
            model.items = [item("only", 5)].concat(items)
            model.hiddenIds = ["only"]
            compare(model.rows[0].title, "Continue playing")
            compare(ids(model, "continue"), [])
        }

        // Nothing played: what "Installed" shows is not in Recently added a second time (RUY-2089).
        function test_a_new_console_shows_each_card_once_data() {
            return [{ tag: "0", count: 0, first: 0, added: [] }, { tag: "1", count: 1, first: 1, added: [] },
                    { tag: "8", count: 8, first: 8, added: [] }, { tag: "9", count: 9, first: 8, added: ["n8"] }]
        }
        function test_a_new_console_shows_each_card_once(data) {
            const items = Array.from({ length: data.count }, (_, n) => item("n" + n, 0, 1))
            const model = make({ items: items })
            compare(model.rows[0].title, "Installed")
            compare(ids(model, "continue").length, data.first)
            compare(ids(model, "added"), data.added)
        }
        // The first game: while it runs the row is still "Installed", from its end the others are new again.
        function test_the_first_game_played() {
            const items = [item("a", 0, 3), item("b", 0, 2), item("c", 0, 1)]
            const model = make({ items: items, runningIds: ["b"] })
            compare(seen(model), "continue:b a c;pinned:;added:")
            model.items = [item("b", 5, 2), item("a", 0, 3), item("c", 0, 1)]
            model.runningIds = []
            compare(model.rows[0].title, "Continue playing")
            compare(seen(model), "continue:b;pinned:;added:c a")
        }
        // "Installed" is not on Home: Recently added is the only place that shows them.
        function test_a_hidden_first_row_takes_nothing_out() {
            const layout = [{ id: "continue", hidden: true }, { id: "added", hidden: false }]
            compare(seen(make({ items: [item("a", 0, 1)], layout: layout })), "added:a")
        }

        function test_pinned_keeps_its_order_and_has_no_cap() {
            const items = played(20)
            const pins = items.map(i => i.id).reverse()
            const model = make({ items: items, pinnedIds: pins.concat(["gone"]) })
            compare(ids(model, "pinned"), pins)
        }

        function test_recently_added_is_unplayed_and_two_weeks_old_newest_first() {
            const model = make({ items: [item("played", 7, 1), item("old", 0, 14), item("almost", 0, 13.99), item("undated", 0),
                                         item("today", 0, 0), item("week", 0, 7), item("running", 0, 2)], runningIds: ["running"] })
            compare(ids(model, "added"), ["today", "week", "almost"])
            model.items = [item("played", 7)].concat(Array.from({ length: 10 }, (_, n) => item("n" + n, 0, 10 - n)))
            compare(ids(model, "added"), ["n9", "n8", "n7", "n6", "n5", "n4", "n3", "n2"])
        }

        // A clock that was set back: what it dates in the future is new.
        function test_an_item_from_the_future_is_new() {
            compare(ids(make({ items: [item("played", 7), item("a", 0, -3)] }), "added"), ["a"])
        }

        // Two installations became one game (or two again): the list is here, the stored Home still names the other one.
        function test_a_pin_and_a_hidden_item_that_name_an_installation() {
            const both = Object.assign(item("a", 5), { installations: [{ id: "a" }, { id: "b" }] })
            const model = make({ items: [both, item("c", 4)], pinnedIds: ["c", "b", "a"] })
            compare(ids(model, "pinned"), ["c", "a"], "the game, once")
            model.hiddenIds = ["b"]
            compare(seen(model), "continue:c;pinned:c;added:")
        }

        function test_rows_are_made_again_only_when_their_content_changes() {
            const items = [item("a", 9), item("new", 0, 13)]
            const model = make({ items: items })
            rowsSpy.target = model
            rowsSpy.clear()
            model.nowMs += 3600 * 1000
            model.items = items.map(i => Object.assign({}, i, { title: "Another" }))
            model.pinnedIds = ["gone"]
            compare(rowsSpy.count, 0)
            model.nowMs += day * 1000
            compare(rowsSpy.count, 1)
            compare(seen(model), "continue:a;pinned:;added:")
        }
    }
}
