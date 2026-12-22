import QtQuick
import QtTest
import RuyaKit

// RuyaKit as a dynamic QML module (ADR-015 A2, Kit-1a): this executable links neither the kit nor its
// plugin, so every type below comes from the shared build on the import path (tst_ruyakit.cpp). Nothing
// here registers a host provider: the kit's adapters (ThemeSource, Sfx, InputSource) run on their
// defaults, as in an app without a host. The hooks themselves are tested in tst_ruyakit_hooks.
Item {
    id: root
    // The singleton a probe object resolved last (resolves()).
    property var seenSingleton: null
    width: 640
    height: 360

    // AC4's button, declared so its type is known (test_a_press_without_a_sound_sink_is_silent).
    PrimaryButton {
        id: playButton
        text: "Play"
    }
    SignalSpy {
        id: acceptSpy
        target: playButton
        signalName: "accepted"
    }
    // RUY-1415: the icon-only SecondaryButton (04 §5.6 "Gear button").
    SecondaryButton {
        id: gearButton
        y: 100
        text: "Game options"
        iconName: "settings"
    }

    // RUY-2088: a grid as the pages place it, in a place of any size, mirrored or not.
    Item {
        id: gridPlace
        height: 400
        RowGrid {
            id: rowGrid
            height: parent.height
            placeWidth: gridPlace.width
            model: 24
            delegate: Item {
                width: rowGrid.itemWidth * rowGrid.u
                height: rowGrid.itemHeight * rowGrid.u
            }
        }
    }

    TestCase {
        name: "RuyaKit"
        when: windowShown

        // The QML types the build listed in the module's qmldir: [{ name, singleton }].
        function listedTypes() {
            const out = []
            const lines = kitProbe.qmldir().split("\n")
            for (let i = 0; i < lines.length; ++i) {
                const m = /^(singleton\s+)?([A-Z]\w*)\s+\d+\.\d+\s+\S+\.qml\s*$/.exec(lines[i].trim())
                if (m)
                    out.push({ name: m[2], singleton: m[1] !== undefined })
            }
            return out
        }

        // Values for the required properties of a type that has some (a theme set takes a theme's, a
        // setting row its kind).
        function requiredOf(name) {
            if (name === "SettingRow")
                return { kind: "page" }
            if (name !== "ThemeSet")
                return {}
            const set = Themes.byKey(Themes.defaultKey)
            const o = { key: "probe", label: "Probe" }
            for (let i = 0; i < Themes.tokenNames.length; ++i)
                o[Themes.tokenNames[i]] = set[Themes.tokenNames[i]]
            return o
        }

        // Whether a singleton of the module resolves in a fresh object (not through this file's imports);
        // the instance is then in root.seenSingleton.
        function resolves(name) {
            root.seenSingleton = null
            const probe = Qt.createQmlObject("import QtQuick\nimport RuyaKit\nQtObject { Component.onCompleted: root.seenSingleton = " + name + " }", root, name)
            probe.destroy()
            return root.seenSingleton !== null && root.seenSingleton !== undefined
        }

        function test_loaded_from_the_shared_build() {
            verify(kitProbe.qmldir().indexOf("module RuyaKit") === 0, "the shared build wrote " + kitProbe.importDir + "/RuyaKit/qmldir")
            const from = kitProbe.codeFileOf(ThemeSource)
            verify(from.length > 0, "ThemeSource's code has a file")
            verify(from !== kitProbe.testExecutable(), "ThemeSource is not linked into the test: " + from)
            verify(from.toLowerCase().indexOf("ruyakit") >= 0, "ThemeSource comes from the RuyaKit library: " + from)
        }

        function test_every_listed_type_instantiates() {
            const types = listedTypes()
            verify(types.length >= 20, "the qmldir lists the kit's types (" + types.length + ")")
            for (let i = 0; i < types.length; ++i) {
                const t = types[i]
                if (t.singleton) {
                    verify(resolves(t.name), "singleton " + t.name)
                    continue
                }
                const c = Qt.createComponent("RuyaKit", t.name)
                compare(c.status, Component.Ready, t.name + ": " + c.errorString())
                const o = c.createObject(root, requiredOf(t.name))
                verify(o !== null, "type " + t.name)
                o.destroy()
            }
        }

        // The C++ singletons, which the qmldir does not list (its .qml lines are the QML types): the host
        // adapters and ArtPalette (RUY-1480), each from the shared build, the adapters on their defaults
        // without a host.
        function test_host_adapters_resolve_on_their_defaults() {
            for (const name of ["ThemeSource", "Sfx", "InputSource", "ArtPalette"]) {
                verify(resolves(name), "singleton " + name)
                const from = kitProbe.codeFileOf(root.seenSingleton)
                verify(from.toLowerCase().indexOf("ruyakit") >= 0, name + " comes from the RuyaKit library: " + from)
            }
            compare(ThemeSource.theme, Themes.defaultKey)
            compare(Theme.themeKey, Themes.defaultKey)
            compare(InputSource.activeFamily, "", "no press yet")
            compare(InputSource.confirmButton, "family")
        }

        // AC4 (RUY-1469): with no host sink, a kit button's press plays nothing and says nothing (no
        // warning, no error); the button still does its job. A cue reaching a sink: tst_ruyakit_hooks.
        function test_a_press_without_a_sound_sink_is_silent() {
            failOnWarning(/.*/)
            playButton.forceActiveFocus()
            verify(playButton.activeFocus, "the button has the focus")
            keyClick(Qt.Key_Return)
            compare(acceptSpy.count, 1, "Accept still fires")
        }

        // RUY-1415 (04 §5.6 "Gear button"): an icon-only secondary button is a circle `rowHeight` (84 u) across with
        // its glyph at `iconM` and no label; `text` is its accessible name; the glyph is filled while it has the focus.
        function test_an_icon_only_secondary_button_is_a_circle_with_its_glyph_data() {
            return [{ tag: "1080p", u: 1 }, { tag: "720p", u: 2 / 3 }]
        }
        function test_an_icon_only_secondary_button_is_a_circle_with_its_glyph(data) {
            gearButton.u = data.u
            compare(Theme.rowHeight, 84)
            fuzzyCompare(gearButton.width, 84 * data.u, 0.01, "84 u across")
            fuzzyCompare(gearButton.height, 84 * data.u, 0.01, "and as high: a circle")
            const face = findChild(gearButton, "buttonFace")
            fuzzyCompare(face.radius, face.width / 2, 0.01, "round")
            verify(!findChild(gearButton, "buttonLabel").visible, "no label is drawn")
            const icon = findChild(gearButton, "buttonIcon")
            verify(icon.visible, "the glyph is")
            compare(icon.name, "settings")
            compare(icon.size, Theme.iconM)
            compare(gearButton.Accessible.name, "Game options", "the text is the accessible name")
            playButton.forceActiveFocus()
            verify(!icon.filled, "outlined at rest")
            gearButton.forceActiveFocus()
            verify(gearButton.activeFocus)
            verify(icon.filled, "filled while focused")
            compare(face.color, Theme.focusFill)
            playButton.forceActiveFocus()
            verify(!icon.filled, "outlined again when the focus leaves")
            gearButton.u = 1
        }

        // RUY-2088 (04 §5.2 "Left edge"): the first card stands on the edge of the grid's place and a row holds `columns`
        // cards, at every size: where the numbers don't come out even, a rounding error may not push the last card down.
        function test_a_grid_starts_at_the_edge_with_all_its_columns_data() {
            return [{ tag: "left to right", mirrored: false }, { tag: "mirrored", mirrored: true }]
        }
        function test_a_grid_starts_at_the_edge_with_all_its_columns(data) {
            gridPlace.LayoutMirroring.enabled = data.mirrored
            gridPlace.LayoutMirroring.childrenInherit = true
            for (const h of [720, 768, 900, 1080, 1200, 1440, 2160]) {
                for (const uiScale of [1, 1.25, 1.5, 2]) {
                    for (const overscan of [0, 0.02, 0.03, 0.05, 0.07, 0.1]) {
                        for (const cardWidth of [Theme.cardWidthHero, 264, 200]) {
                            gridPlace.width = h * 16 / 9 * (1 - 2 * overscan)
                            rowGrid.u = h / 1080 * uiScale
                            rowGrid.itemWidth = cardWidth
                            rowGrid.forceLayout()
                            const at = h + "p, " + uiScale + ", overscan " + overscan + ", cards " + cardWidth
                            const first = rowGrid.itemAtIndex(0)
                            const x = first.mapToItem(gridPlace, 0, 0).x
                            fuzzyCompare(data.mirrored ? gridPlace.width - x - first.width : x, 0, 0.5, at)
                            compare(rowGrid.itemAtIndex(rowGrid.columns - 1).y, first.y, at + ": the last column")
                            verify(rowGrid.itemAtIndex(rowGrid.columns).y > first.y, at + ": the next row")
                        }
                    }
                }
            }
        }
    }
}
