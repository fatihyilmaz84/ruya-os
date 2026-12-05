import QtQuick
import QtTest
import RuyaKit

// RuyaKit as a dynamic QML module (ADR-015 A2, Kit-1a): this executable links neither the kit nor its
// plugin, so every type below comes from the shared build on the import path (tst_ruyakit.cpp).
Item {
    id: root
    // The singleton a probe object resolved last (test_every_listed_type_instantiates).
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

        // Values for the required properties of a type that has some (a theme set takes a theme's).
        function requiredOf(name) {
            if (name !== "ThemeSet")
                return {}
            const set = Themes.byKey(Themes.defaultKey)
            const o = { key: "probe", label: "Probe" }
            for (let i = 0; i < Themes.tokenNames.length; ++i)
                o[Themes.tokenNames[i]] = set[Themes.tokenNames[i]]
            return o
        }

        function cleanup() {
            ThemeSource.theme = Themes.defaultKey
            ThemeSource.reducedMotion = false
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
                    root.seenSingleton = null
                    const probe = Qt.createQmlObject("import QtQuick\nimport RuyaKit\nQtObject { Component.onCompleted: root.seenSingleton = " + t.name + " }", root, t.name)
                    verify(root.seenSingleton !== null && root.seenSingleton !== undefined, "singleton " + t.name)
                    probe.destroy()
                    continue
                }
                const c = Qt.createComponent("RuyaKit", t.name)
                compare(c.status, Component.Ready, t.name + ": " + c.errorString())
                const o = c.createObject(root, requiredOf(t.name))
                verify(o !== null, "type " + t.name)
                o.destroy()
            }
        }

        function test_theme_source_drives_the_tokens() {
            ThemeSource.reducedMotion = true   // the switch is then immediate (tintMs 0)
            compare(Theme.themeKey, Themes.defaultKey)
            const before = Theme.background
            const target = Themes.byKey("ember")
            verify(!Qt.colorEqual(before, target.background), "the two themes differ")
            ThemeSource.theme = "ember"
            tryCompare(Theme, "themeKey", "ember")
            verify(Qt.colorEqual(Theme.background, target.background), "Theme.background follows ThemeSource.theme: " + Theme.background)
            compare(Theme.reducedMotion, true)

            ThemeSource.tier = "performance"
            compare(Theme.blurMax, 0)
            ThemeSource.tier = "high"
            compare(Theme.blurMax, 64)
            ThemeSource.uiScale = 1.5
            compare(Theme.uiScale, 1.5)
            ThemeSource.uiScale = 1
            ThemeSource.safeArea = 0.08
            compare(Theme.safeArea, 0.08)
            ThemeSource.safeArea = 0.05
            ThemeSource.language = "tr"
            compare(CapsText.upper("risk"), "RİSK")
            ThemeSource.language = "en"
        }
    }
}
