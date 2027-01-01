import QtQuick
import QtTest
import RuyaShell

// The controls pages at large text (RUY-2499, 04 §5.20): Buttons and sticks, Remap buttons, a stick's page and a
// controller's page at every UI size, in English and Turkish. Each page is walked with Down from its first row to its
// last, and at every step: the focused row is whole in the pane, nothing in a row on screen overlaps or leaves its row,
// no text is cut, the pane and the left column end over the hint bar, and no note stands on top without its row.
// Signs in as Ada (p2, no PIN).
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: shellComponent
        Shell { anchors.fill: parent; version: "test"; focus: true }
    }

    TestCase {
        id: tc
        name: "ControlsLargeText"
        when: windowShown

        readonly property string ds: "bluetooth-054c-0ce6-3f2a9c41d0b7"
        readonly property string racer: "flatpak:org.example.Racer"
        property Shell shell: null

        function find(name) { return findChild(tc.shell, name) }

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Session.mockReset()
            Input.mockFail(false)
            Input.mockResetDevices()
            Input.mockActiveInput("", "")
            Input.mockResetProfiles()
        }
        function cleanup() {
            Input.mockResetProfiles()
            DeviceSettings.language = "en"
            DeviceSettings.overscan = 0.05
            Display.setUiScale(100)
            host.width = 1920
            host.height = 1080
        }

        function start(data) {
            host.width = data.w
            host.height = data.h
            DeviceSettings.language = data.lang
            DeviceSettings.overscan = data.edge ?? 0.05
            Library.resetMockForTests("playwith")
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            tc.shell = createTemporaryObject(shellComponent, host)
            verify(tc.shell)
            tc.shell.forceActiveFocus()
            tryVerify(() => Profiles.profiles.length === 3)
            tryVerify(() => find("profileList").activeFocus, 2000, "picker has focus on start")
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Return)
            tryCompare(Profiles, "activeProfile", "p2")
            tryCompare(Library, "profile", "p2")
            tryVerify(() => find("homeDetails").activeFocus || find("homePlay").activeFocus, 2000, "Home has the focus")
            wait(50)                // the Return that signed in has been released
            Display.setUiScale(data.scale)
            tryCompare(Theme, "uiScale", data.scale / 100)
        }

        function open(key, params, bodyName) {
            tc.shell.openPage(key, params)
            tryCompare(tc.shell, "currentPage", key)
            tryVerify(() => find(bodyName) && find(bodyName).activeFocus, 3000, "the pane has the focus")
            tryVerify(() => GameControls.ready, 3000)
            wait(Theme.pageMs + 50)
            return find("page_" + key)
        }

        function rect(item, within) {
            const at = item.mapToItem(within, 0, 0)
            return { x: at.x, y: at.y, w: item.width, h: item.height }
        }
        // What a text paints, which may be less than its item.
        function painted(text, within) {
            const r = rect(text, within)
            const spare = text.width - text.leftPadding - text.rightPadding - text.contentWidth
            const shift = text.horizontalAlignment === Text.AlignRight ? spare
                        : text.horizontalAlignment === Text.AlignHCenter ? spare / 2 : 0
            const top = text.verticalAlignment === Text.AlignVCenter ? (text.height - text.contentHeight) / 2 : text.topPadding
            return { x: r.x + text.leftPadding + shift, y: r.y + top, w: text.contentWidth, h: text.contentHeight }
        }
        // The texts and controls drawn in `item`: { name, rect, text } in `row`'s coordinates.
        function parts(item, row, found) {
            const named = ["arrowLeft", "arrowRight", "switchTrack", "sliderTrack", "targetGlyph", "rowGlyph", "chevron"]
            for (const c of item.children) {
                if (!c.visible || c.opacity === 0)
                    continue
                if (named.indexOf(c.objectName) >= 0 || String(c).startsWith("ButtonGlyph") || String(c).startsWith("Icon")) {
                    found.push({ name: c.objectName, rect: rect(c, row), text: null })
                } else if (c.contentWidth !== undefined && c.elide !== undefined) {
                    if (c.text !== "")
                        found.push({ name: c.objectName + " '" + c.text + "'", rect: painted(c, row), text: c })
                } else {
                    parts(c, row, found)
                }
            }
            return found
        }
        function checkRow(row, where) {
            if (String(row).startsWith("GroupLabel"))      // its text reaches into the row gap by design
                return
            const list = parts(row, row, [])
            for (const p of list) {
                const at = where + ": " + row.objectName + " " + p.name
                verify(p.rect.x >= -0.5 && p.rect.x + p.rect.w <= row.width + 0.5, at + " inside its row's width")
                // A glyph note sits 4 u closer to its row than the row gap (04 §5).
                verify(p.rect.y >= (isNote(row) ? -4 * Theme.uiScale * host.height / 1080 - 0.5 : -1) && p.rect.y + p.rect.h <= row.height + 1, at + " inside its row's height: " + p.rect.y + " + " + p.rect.h + " in " + row.height)
                if (p.text)
                    verify(!p.text.truncated, at + " is not cut")
            }
            for (let i = 0; i < list.length; ++i) {
                for (let j = i + 1; j < list.length; ++j) {
                    const a = list[i].rect
                    const b = list[j].rect
                    const apart = a.x + a.w <= b.x + 0.5 || b.x + b.w <= a.x + 0.5 || a.y + a.h <= b.y + 0.5 || b.y + b.h <= a.y + 0.5
                    verify(apart, where + ": " + row.objectName + ": " + list[i].name + " over " + list[j].name)
                }
            }
        }
        function isNote(item) {
            return String(item).startsWith("SettingNote") || String(item).startsWith("GlyphNote")
        }
        // The column's items in order, and whether each is in the pane's view.
        function column(body) {
            const inner = body.viewport.children[0].children[0].contentItem.children[0]
            const items = []
            for (const c of inner.children) {
                if (c.visible && c.height > 0)
                    items.push(c)
            }
            return items
        }
        // A heading is read from its words: the headroom over them is scrolled past.
        function inView(body, item) {
            const r = rect(item, body.viewport)
            const head = item.headroom ?? 0
            return r.y + head >= -0.5 && r.y + r.h <= body.viewport.height + 0.5
        }

        function checkStep(page, body, where, seen) {
            const items = column(body)
            const focused = items.find(i => i.activeFocus)
            verify(focused, where + ": a row has the focus")
            tryVerify(() => inView(body, focused), 1000, where + ": " + focused.objectName + " is whole in view")
            const shown = items.filter(i => inView(body, i))
            for (const item of shown) {
                checkRow(item, where)
                seen.add(item)
            }
            const first = shown[0]
            // A note under a row is never on top without it (the first note of the column has its row under it).
            if (isNote(first) && !first.activeFocus)
                compare(items.indexOf(first), 0, where + ": " + first.objectName + " is on top without its row")
        }

        // Every text the pane holds by itself has been whole in view (04 §5.20). A heading is read with what stands
        // under it. A disabled row is no stop, so this promises nothing for it.
        function checkAllSeen(body, seen, where) {
            const items = column(body)
            for (let k = 0; k < items.length; ++k) {
                const item = items[k]
                const heading = String(item).startsWith("GroupLabel")
                if (!item.enabled || (heading && k + 1 === items.length))
                    continue
                const needs = isNote(item) ? item.naturalHeight + 2 * Theme.spaceXs * body.u
                            : heading ? items[k + 1].y + items[k + 1].height - body.topOf(item) : item.height
                if (needs <= body.height)
                    verify(seen.has(item), where + ": '" + (item.text ?? item.label) + "' was whole at some step")
            }
        }

        // Down to the end and back up; the number of stops.
        function walk(page, body, where) {
            let last = null
            let stops = 0
            const down = new Set()
            const up = new Set()
            // From the top: a note over the first row is a stop of its own where the two do not fit.
            for (let i = 0; i < 3; ++i) {
                keyClick(Qt.Key_Up)
                wait(Theme.focusMs + 20)
            }
            for (let i = 0; i < 60; ++i) {
                wait(Theme.focusMs + 20)
                checkStep(page, body, where, down)
                const now = column(body).find(c => c.activeFocus)
                if (now === last)
                    break
                last = now
                ++stops
                keyClick(Qt.Key_Down)
            }
            // Back up: the same rules hold going up.
            for (const item of column(body)) {
                if (inView(body, item))
                    up.add(item)
            }
            for (let i = 0; i < stops; ++i) {
                keyClick(Qt.Key_Up)
                wait(Theme.focusMs + 20)
                checkStep(page, body, where + " (up)", up)
            }
            checkAllSeen(body, down, where)
            checkAllSeen(body, up, where + " (up)")
            const bottom = rect(body, tc.shell)
            verify(bottom.y + bottom.h <= host.height - Theme.hintBand(page.u) + 0.5, where + ": the pane ends over the hint bar")
            return stops
        }

        function checkColumn(page, name, shown, where) {
            const side = findChild(page, name)
            compare(side.visible, shown, where + ": the left column")
            if (!shown)
                return
            verify(side.height <= page.contentHeight + 0.5, where + ": the column ends over the hint bar")
            checkRow(side, where)
        }

        function cases() {
            const out = []
            for (const lang of ["en", "tr"]) {
                for (const scale of [100, 125, 150, 200])
                    out.push({ tag: lang + "-" + scale, lang: lang, scale: scale, w: 1920, h: 1080 })
                out.push({ tag: lang + "-720-200", lang: lang, scale: 200, w: 1280, h: 720 })
                out.push({ tag: lang + "-edge-200", lang: lang, scale: 200, w: 1920, h: 1080, edge: 0.1 })
            }
            return out
        }

        function test_controls_data() { return cases() }
        function test_controls(data) {
            start(data)
            const narrow = data.scale === 200
            for (const item of ["", racer]) {
                const page = open("controls", item === "" ? { id: ds } : { id: ds, item: item, title: "Turbo Racer" }, "controlsBody")
                const where = data.tag + " controls " + item
                checkColumn(page, "controlsIntro", !narrow, where)
                const note = findChild(page, "columnNote")
                compare(note.visible, narrow, where + ": the note in the column's place")
                verify(findChild(page, "rowAppliesTo").activeFocus, where + ": the focus starts on the first row")
                walk(page, findChild(page, "controlsBody"), where)
                keyClick(Qt.Key_Escape)
                tryVerify(() => find("page_controls") === null, 3000, "the page has gone")
            }
        }

        // A game whose other pad is set separately: a note over the rows of one game, the longest column these pages have.
        function test_a_game_with_another_pad_set_data() {
            const out = []
            for (const lang of ["en", "tr"]) {
                for (const edge of [0.05, 0.1])
                    out.push({ tag: lang + "-200-" + edge, lang: lang, scale: 200, w: 1920, h: 1080, edge: edge })
            }
            return out
        }
        function test_a_game_with_another_pad_set(data) {
            start(data)
            Input.saveProfile("p2", JSON.stringify({ schema_version: 1, id: "pad", name: "Pad",
                                                     scope: { type: "game", game_id: racer },
                                                     match: { device: "bluetooth-057e-2009-b7c0e1f2a3d4" },
                                                     mappings: [{ from: "l1", to: { type: "button", code: "south" } }] }))
            Input.assignProfile("p2", racer, "device:bluetooth-057e-2009-b7c0e1f2a3d4", "pad")
            const page = open("controls", { id: ds, item: racer, title: "Turbo Racer" }, "controlsBody")
            tryVerify(() => findChild(page, "otherPadNote").visible, 2000)
            wait(50)
            walk(page, findChild(page, "controlsBody"), data.tag)
        }

        // A guest or another player navigates (RUY-2500): the note over the rows of each page, and on a game's stick
        // page the longer second lines. The capture offers what lies below in one line more.
        function test_a_game_another_player_navigates_data() {
            const out = []
            for (const lang of ["en", "tr"])
                out.push({ tag: lang + "-edge-200", lang: lang, scale: 200, w: 1920, h: 1080, edge: 0.1 },
                         { tag: lang + "-edge-100", lang: lang, scale: 100, w: 1920, h: 1080, edge: 0.1 })
            return out
        }
        function test_a_game_another_player_navigates(data) {
            start(data)
            const pro = "bluetooth-057e-2009-b7c0e1f2a3d4"
            Input.saveProfile("p2", JSON.stringify({ schema_version: 1, id: "own", name: "Own", scope: { type: "game", game_id: racer },
                                                     mappings: [{ from: "south", to: { type: "button", code: "east" } }] }))
            Input.assignProfile("p2", racer, "", "own")
            Input.joinPlayer(pro, "p3")
            tryVerify(() => Input.devices.find(d => d.id === pro).profile === "p3")
            Input.setNavigator(pro)
            tryCompare(Input, "navigator", pro)
            for (const [key, body, extra] of [["controls", "controlsBody", {}], ["controlsStick", "stickBody", { side: "left" }],
                                              ["controlsRemap", "remapBody", {}]]) {
                const page = open(key, Object.assign({ id: ds, item: racer, title: "Turbo Racer" }, extra), body)
                const whose = findChild(page, key !== "controlsStick" && data.scale !== 200 ? "controlsWhose" : "whoseLine")
                tryVerify(() => whose.visible && whose.text === GameControls.whoseLine, 2000, key)
                verify(GameControls.whoseLine !== "", key)
                wait(Theme.focusMs + 100)
                // The small preview's numbers stay inside its square, which the line has made lower.
                if (key === "controlsStick" && findChild(page, "stickSquare").visible) {
                    const readout = findChild(page, "stickSquareReadout")
                    tryVerify(() => readout.height <= findChild(page, "stickSquare").height + 0.5, 2000,
                              data.tag + ": the readout, " + readout.height + " in " + findChild(page, "stickSquare").height)
                }
                // One whole line over the rows, on screen from the start, the focus on a row.
                if (whose.objectName === "whoseLine") {
                    const pane = findChild(page, body)
                    verify(!whose.truncated && whose.lineCount === 1, data.tag + " " + key + ": the line is whole")
                    verify(rect(whose, page).y + whose.height <= rect(pane, page).y + 0.5, data.tag + " " + key + ": over the rows")
                    verify(column(pane).find(c => c.activeFocus) !== undefined, key + ": the focus is on a row")
                }
                walk(page, findChild(page, body), data.tag + " " + key)
                if (key === "controlsStick") {
                    // A long second line would push the bar out: every slider keeps one to see and use.
                    for (const name of ["rowInner", "rowOuter", "rowAnti", "rowSensitivity"]) {
                        const track = findChild(findChild(page, name), "sliderTrack")
                        verify(track.width >= 100 * page.u, data.tag + " " + name + ": the slider's track is " + track.width)
                    }
                }
                if (key !== "controlsRemap") {
                    keyClick(Qt.Key_Escape)
                    tryVerify(() => find("page_" + key) === null, 3000, "the page has gone")
                }
            }
        }

        // The big preview goes where what it holds is taller than the page: in Turkish at a wide screen edge a caption
        // wraps.
        function test_the_big_preview_holds_what_it_shows_data() {
            return [{ tag: "en-100", lang: "en", scale: 100, w: 1920, h: 1080, big: true },
                    { tag: "tr-100", lang: "tr", scale: 100, w: 1920, h: 1080, big: true },
                    { tag: "tr-edge-100", lang: "tr", scale: 100, w: 1920, h: 1080, edge: 0.1, big: false }]
        }
        function test_the_big_preview_holds_what_it_shows(data) {
            start(data)
            const page = open("controlsStick", { id: ds, side: "left" }, "stickBody")
            const preview = findChild(page, "stickPreview")
            compare(preview.visible, data.big, data.tag + ": the big preview, " + page.contentHeight + " for " + page.previewWanted)
            compare(findChild(page, "stickSquare").visible, !data.big)
            if (data.big) {
                const live = findChild(page, "stickPreviewLive")
                tryVerify(() => live.y + live.height <= preview.height - Theme.spaceXl * page.u + 0.5, 2000,
                          data.tag + ": it ends inside its panel: " + live.height + " in " + preview.height)
                verify(Math.abs(live.height + 2 * Theme.spaceXl * page.u - page.previewWanted) <= 2 * page.u,
                       "what was counted is what is there: " + live.height + " for " + page.previewWanted)
            }
        }

        // 04 §5.20 "Which game": the game first, recognisable also where its name is very long, and the page's name after
        // it, so that the two sticks' pages differ. A screen reader hears the whole title.
        function test_the_title_names_the_game_first_data() {
            const out = []
            for (const lang of ["en", "tr"]) {
                for (const edge of [0.05, 0.1]) {
                    for (const [kind, game] of [["short", "Doom"],
                                                ["long", "Extraordinary Adventures of the Very Long Name: Deluxe Edition"]])
                        out.push({ tag: lang + "-720-200-" + edge + "-" + kind, lang: lang, scale: 200, w: 1280, h: 720,
                                   edge: edge, game: game })
                }
            }
            return out
        }
        function test_the_title_names_the_game_first(data) {
            start(data)
            const shown = []
            for (const [key, body, extra] of [["controls", "controlsBody", {}], ["controlsRemap", "remapBody", {}],
                                              ["controlsStick", "stickBody", { side: "left" }],
                                              ["controlsStick", "stickBody", { side: "right" }]]) {
                const page = open(key, Object.assign({ id: ds, item: racer, title: data.game }, extra), body)
                const heading = findChild(page, "pageTitle")
                const where = data.tag + " " + key + " '" + heading.text + "'"
                verify(page.title.startsWith(data.game + " · "), where + ": the game, then the page")
                compare(heading.Accessible.name, page.title, where)
                verify(heading.text.startsWith(data.game.slice(0, 4)), where + ": the game shows")
                const words = page.title.slice(data.game.length + 3)
                verify(heading.text.indexOf(" · " + words.slice(0, 3)) > 0, where + ": the page's name shows")
                if (data.game.length < 8)
                    verify(heading.text.startsWith(data.game + " · "), where + ": a short name is whole")
                verify(heading.contentWidth <= page.width - 2 * page.marginX, where + ": in the safe area")
                shown.push(heading.text)
                keyClick(Qt.Key_Escape)
                tryVerify(() => find("page_" + key) === null, 3000, "the page has gone")
            }
            verify(shown[2] !== shown[3], data.tag + ": left and right differ: " + shown[2])
        }

        function test_remap_data() { return cases() }
        function test_remap(data) {
            start(data)
            const page = open("controlsRemap", { id: ds }, "remapBody")
            checkColumn(page, "remapIntro", data.scale !== 200, data.tag + " remap")
            verify(findChild(page, "remap_south").activeFocus, "the focus starts on the first row")
            compare(walk(page, findChild(page, "remapBody"), data.tag + " remap") >= GameControls.sources.length, true, "every row")
        }

        function test_stick_data() {
            return cases().concat([{ tag: "en-43-200", lang: "en", scale: 200, w: 1440, h: 1080 }])
        }
        function test_stick(data) {
            start(data)
            const page = open("controlsStick", { id: ds, side: "left" }, "stickBody")
            const where = data.tag + " stick"
            const preview = findChild(page, "stickPreview")
            const square = findChild(page, "stickSquare")
            const line = findChild(page, "stickReadoutLine")
            compare(preview.visible, data.scale === 100, where + ": the big preview")
            compare(square.visible, data.scale > 100 && data.w !== 1440, where + ": the small preview")
            compare(line.visible, data.w === 1440, where + ": the readout line")
            const body = findChild(page, "stickBody")
            if (square.visible) {
                verify(square.height <= body.height + 0.5, where + ": the square is no taller than the pane")
                verify(body.width >= body.minWidth - 0.5, where + ": the rows keep their width")
                for (const name of ["readoutIn", "readoutOut"]) {
                    const number = findChild(square, name)
                    verify(number.contentWidth <= number.width + 0.5, where + ": " + name + " fits")
                }
                checkRow(findChild(square, "stickSquareReadout"), where)
            }
            walk(page, body, where)
        }

        // 04 §5.20: a row with two lines never leaves its second line out (RUY-2542). At these sizes it is not whole on one
        // line left of the stepper; the lowest pane has a line over it about whose controls these are.
        function test_a_stacked_row_keeps_its_second_line_data() {
            return [{ tag: "en-200", lang: "en", scale: 200, w: 1920, h: 1080, game: false },
                    { tag: "tr-edge-200", lang: "tr", scale: 200, w: 1920, h: 1080, edge: 0.1, game: false },
                    { tag: "tr-edge-200-guest", lang: "tr", scale: 200, w: 1920, h: 1080, edge: 0.1, game: true }]
        }
        function test_a_stacked_row_keeps_its_second_line(data) {
            start(data)
            if (data.game) {
                const pro = "bluetooth-057e-2009-b7c0e1f2a3d4"
                Input.joinPlayer(pro, "p3")
                tryVerify(() => Input.devices.find(d => d.id === pro).profile === "p3")
                Input.setNavigator(pro)
                tryCompare(Input, "navigator", pro)
            }
            const page = open("controlsStick", Object.assign({ id: ds, side: "left" },
                                                             data.game ? { item: racer, title: "Turbo Racer" } : {}), "stickBody")
            const row = findChild(page, "rowCurve")
            const detail = findChild(row, "detail")
            verify(row.detail !== "" && row.wraps, data.tag + ": the row has two lines")
            verify(detail.visible && detail.text === row.detail, data.tag + ": the second line is drawn")
            verify(!detail.truncated, data.tag + ": whole: " + detail.text)
            compare(detail.lineCount, 2, data.tag + ": on two lines")
            checkRow(row, data.tag)
        }

        // The square follows the focused row.
        function test_the_square_shows_the_plot_of_the_row() {
            start({ lang: "en", scale: 200, w: 1920, h: 1080 })
            const page = open("controlsStick", { id: ds, side: "left" }, "stickBody")
            const plot = findChild(page, "plotSmall")
            const want = { rowInner: "position", rowOuter: "position", rowAnti: "response", rowCurve: "response",
                           rowSensitivity: "response", rowInvert: "position", rowResetStick: "position" }
            for (const name in want) {
                tryVerify(() => findChild(page, name).activeFocus, 1000, name)
                compare(plot.kind, want[name], name)
                keyClick(Qt.Key_Down)
            }
        }

        function test_controller_data() { return cases() }
        function test_controller(data) {
            start(data)
            const page = open("controller", { id: ds }, "controllerBody")
            const where = data.tag + " controller"
            checkColumn(page, "controllerFacts", data.scale !== 200, where)
            compare(findChild(page, "columnNote").visible, data.scale === 200, where + ": the note in the column's place")
            verify(findChild(page, "rowButtonTest").activeFocus, "the focus starts on the first row")
            walk(page, findChild(page, "controllerBody"), where)
        }

        // The capture dialog with the longest button name: card and texts inside the safe area, nothing cut.
        function test_the_capture_dialog_stays_in_the_safe_area_data() {
            const rows = []
            for (const lang of ["en", "tr"]) {
                for (const edge of [0.05, 0.1])
                    rows.push({ tag: lang + " edge " + Math.round(edge * 100), lang: lang, scale: 200, w: 1920, h: 1080, edge: edge })
            }
            return rows
        }
        function openLongestCapture() {
            const page = open("controlsRemap", { id: ds }, "remapBody")
            const longest = GameControls.sources.slice().sort((a, b) => GameControls.buttonName(b, page.family).length
                                                                        - GameControls.buttonName(a, page.family).length)[0]
            page.startCapture(longest)
            tryVerify(() => find("remapCapturePanel") !== null && !find("remapBody").activeFocus, 2000, "the dialog is open")
            wait(Theme.pageMs + 100)
        }
        function verifyInSafeArea(item, edge, name) {
            const a = item.mapToItem(host, 0, 0)
            const b = item.mapToItem(host, item.width, item.height)
            verify(a.x >= edge * host.width - 0.5 && b.x <= (1 - edge) * host.width + 0.5, name + " across: " + a.x + " to " + b.x)
            verify(a.y >= edge * host.height - 0.5 && b.y <= (1 - edge) * host.height + 0.5, name + " down: " + a.y + " to " + b.y)
        }
        function test_the_capture_dialog_stays_in_the_safe_area(data) {
            start(data)
            openLongestCapture()
            verifyInSafeArea(find("remapCapturePanel"), data.edge, "the card")
            const panel = find("remapCapturePanel")
            const card = panel.mapToItem(host, 0, 0)
            const end = panel.mapToItem(host, panel.width, panel.height)
            for (const name of ["remapCaptureTitle", "remapCaptureDetail"]) {
                const text = find(name)
                // What it paints, centred in its item; mapped by its corners, as a tall card is scaled down.
                const from = text.mapToItem(host, (text.width - text.contentWidth) / 2, 0)
                const to = text.mapToItem(host, (text.width + text.contentWidth) / 2, text.contentHeight)
                verify(from.x >= card.x - 0.5 && to.x <= end.x + 0.5 && from.y >= card.y - 0.5 && to.y <= end.y + 0.5,
                       name + " is in the card: " + from.x + " to " + to.x + " in " + card.x + " to " + end.x)
                verify(!text.truncated, name + " is not cut")
            }
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("remapBody").activeFocus, 3000)
        }

        function test_no_capture_while_the_profile_is_read() {
            start({ lang: "en", scale: 100, w: 1920, h: 1080 })
            open("controlsRemap", { id: ds }, "remapBody")
            const read = GameControls.loadedKey
            GameControls.loadedKey = null
            keyClick(Qt.Key_Return)
            wait(Theme.pageMs + 100)
            verify(find("remapBody").activeFocus, "no dialog")
            verify(find("remapCapturePanel") === null, "it was not built")
            GameControls.loadedKey = read
            keyClick(Qt.Key_Return)
            tryVerify(() => find("remapCapturePanel") !== null && !find("remapBody").activeFocus, 2000, "it opens once the profile is here")
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("remapBody").activeFocus, 3000)
        }

        // The import sheet at the largest text and screen edge: it and its title stay inside the safe area.
        function test_the_import_sheet_stays_in_the_safe_area() {
            Storage.mockPlugStick()
            tryVerify(() => Storage.volumes.some(v => v.id === "vol-stick" && v.mounted))
            start({ lang: "tr", scale: 200, w: 1920, h: 1080, edge: 0.1 })
            open("controls", { id: ds }, "controlsBody")
            const body = find("controlsBody")
            for (let i = 0; i < 20 && !(find("rowImport") && find("rowImport").activeFocus); ++i)
                keyClick(Qt.Key_Down)
            verify(find("rowImport").activeFocus, "on Import")
            keyClick(Qt.Key_Return)
            tryVerify(() => find("controlsImport") !== null && find("controlsImport").shown, 2000, "the picker opens")
            wait(Theme.pageMs + 100)
            verifyInSafeArea(find("controlsImportPanel"), 0.1, "the sheet")
            verifyInSafeArea(find("controlsImportTitle"), 0.1, "its title")
            keyClick(Qt.Key_Escape)
            tryVerify(() => body.activeFocus, 3000)
            Storage.mockReset()
        }

        // ---- Screenshots (dev.ps1 shots) ---------------------------------------------------------------

        // A very long game name in the titles (04 §5.20 "Which game").
        function test_zz_title_screenshots_data() {
            return ["en", "tr"].map(lang => ({ tag: lang + "-720-edge-200", lang: lang }))
        }
        function test_zz_title_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const game = "Extraordinary Adventures of the Very Long Name: Deluxe Edition"
            start({ lang: data.lang, scale: 200, w: 1280, h: 720, edge: 0.1 })
            open("controls", { id: ds, item: racer, title: game }, "controlsBody")
            shot("long-buttons", data.tag)
            closePage("controls")
            open("controlsStick", { id: ds, side: "right", item: racer, title: game }, "stickBody")
            shot("long-stick", data.tag)
        }

        function test_zz_screenshots_data() {
            return [{ tag: "en-100", lang: "en", scale: 100, w: 1920, h: 1080 }, { tag: "tr-150", lang: "tr", scale: 150, w: 1920, h: 1080 },
                    { tag: "en-200", lang: "en", scale: 200, w: 1920, h: 1080 }, { tag: "tr-200", lang: "tr", scale: 200, w: 1920, h: 1080 },
                    { tag: "tr-edge-200", lang: "tr", scale: 200, w: 1920, h: 1080, edge: 0.1 }]
        }
        function shot(name, tag) {
            wait(700)
            grabImage(tc.shell).save(shotsDir + "/controls-large-" + name + "-" + tag + ".png")
        }
        function down(count) {
            for (let i = 0; i < count; ++i)
                keyClick(Qt.Key_Down)
        }
        function closePage(key) {
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("page_" + key) === null, 3000, "the page has gone")
        }
        // The first note that is a stop of its own, walking down from the top of the pane.
        function shotStop(bodyName, tag) {
            const body = find(bodyName)
            for (let i = 0; i < 24; ++i) {
                keyClick(Qt.Key_Down)
                const item = body.focusedItem
                if (item && body.isNote(item)) {
                    shot("stop-" + bodyName, tag)
                    return
                }
            }
        }
        function test_zz_stop_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const tag = "tr-edge-200"
            start({ lang: "tr", scale: 200, w: 1920, h: 1080, edge: 0.1 })
            open("controls", { id: ds, item: racer, title: "Turbo Racer" }, "controlsBody")
            shot("title", tag)
            shotStop("controlsBody", tag)
            closePage("controls")
            openLongestCapture()
            shot("capture-longest", tag)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("remapBody").activeFocus, 3000)
            shotStop("remapBody", tag)
            closePage("controlsRemap")
            open("controlsStick", { id: ds, side: "left" }, "stickBody")
            shotStop("stickBody", tag)
            closePage("controlsStick")
            open("controller", { id: ds }, "controllerBody")
            shotStop("controllerBody", tag)
            closePage("controller")
            tc.shell.openPage("settings", { category: "about" })
            tryCompare(tc.shell, "currentPage", "settings")
            wait(Theme.pageMs + 100)
            keyClick(Qt.Key_Right)
            tryVerify(() => find("aboutVersion") !== null && find("aboutVersion").activeFocus, 3000)
            shotStop("paneAbout", tag)
        }
        function test_zz_screenshots(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            start(data)
            open("controls", { id: ds, item: racer, title: "Turbo Racer" }, "controlsBody")
            shot("buttons", data.tag)
            down(1)
            shot("buttons-layout", data.tag)
            down(10)
            shot("buttons-low", data.tag)
            closePage("controls")
            open("controlsRemap", { id: ds }, "remapBody")
            shot("remap", data.tag)
            down(9)
            shot("remap-low", data.tag)
            keyClick(Qt.Key_Return)
            tryVerify(() => !find("remapBody").activeFocus, 2000, "the capture has the keys")
            shot("remap-capture", data.tag)
            keyClick(Qt.Key_Escape)
            tryVerify(() => find("remapBody").activeFocus, 3000)
            closePage("controlsRemap")
            open("controlsStick", { id: ds, side: "left" }, "stickBody")
            shot("stick", data.tag)
            down(2)
            shot("stick-anti", data.tag)
            down(3)
            shot("stick-invert", data.tag)
            closePage("controlsStick")
            open("controller", { id: ds }, "controllerBody")
            shot("pad", data.tag)
            down(3)
            shot("pad-layout", data.tag)
            // The first row under "What it can do": the heading over it (RUY-2542).
            const body = find("controllerBody")
            for (let i = 0; i < 12 && !(body.focusedRow && body.focusedRow.objectName.startsWith("cap_")); ++i)
                keyClick(Qt.Key_Down)
            shot("pad-heading", data.tag)
            down(10)
            shot("pad-low", data.tag)
        }

        // A step on a row while its profile is still being read is not shown, and nothing is saved.
        function test_a_step_while_the_profile_is_read_is_not_shown_data() {
            return [{ tag: "stick", key: "controlsStick", body: "stickBody", row: "rowInner", downs: 0, params: { id: ds, side: "left" } },
                    { tag: "controls", key: "controls", body: "controlsBody", row: "rowLayout", downs: 1, params: { id: ds } }]
        }
        function test_a_step_while_the_profile_is_read_is_not_shown(data) {
            start({ lang: "en", scale: 100, w: 1920, h: 1080 })
            const page = open(data.key, data.params, data.body)
            const row = findChild(page, data.row)
            tryVerify(() => findChild(page, data.body).activeFocus)
            down(data.downs)
            tryVerify(() => row.activeFocus)
            const before = row.value
            Input.mockClearProfileCalls()
            const read = GameControls.loadedKey
            GameControls.loadedKey = null
            keyClick(Qt.Key_Right)
            compare(row.value, before, "the row did not move")
            compare(Input.mockProfileCalls().length, 0, "nothing was asked")
            GameControls.loadedKey = read
            keyClick(Qt.Key_Right)
            verify(row.value !== before, "and it does once the profile is here")
        }
    }
}
