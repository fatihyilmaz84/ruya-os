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
        // adapters, each from the shared build, on its defaults without a host.
        function test_host_adapters_resolve_on_their_defaults() {
            for (const name of ["ThemeSource", "Sfx", "InputSource"]) {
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
            const c = Qt.createComponent("RuyaKit", "PrimaryButton")
            compare(c.status, Component.Ready, c.errorString())
            const button = c.createObject(root, { text: "Play" })
            // From here on: the press (creating the first Text may warn about the platform's fonts).
            failOnWarning(/.*/)
            const spy = Qt.createQmlObject("import QtTest\nSignalSpy { signalName: \"accepted\" }", root, "spy")
            spy.target = button
            button.forceActiveFocus()
            verify(button.activeFocus, "the button has the focus")
            keyClick(Qt.Key_Return)
            compare(spy.count, 1, "Accept still fires")
            spy.destroy()
            button.destroy()
        }
    }
}
